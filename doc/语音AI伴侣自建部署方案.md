# 阿里云 GPU 语音 AI 伴侣自建部署方案

> 目标：先在本地 Ubuntu 虚拟机完成模型、镜像、配置准备，再打包为阿里云自定义镜像；云端只做 GPU 驱动适配和一键启动。\
> 适用范围：个人学习、私有部署、合规的成年人角色扮演/语音互动。请不要生成或传播违法、侵权、未成年人相关或未经授权的真人拟声内容。

## 0. 本次修订与检测结论

```shellscript
```

- git clone https\://github.com/your-username/AIModelDeploy.git /opt/AIModelDeploy原文中的命令被 Markdown 链接包裹，例如 `curl -fsSL [https://get.docker.com](https://get.docker.com)`，复制到终端会直接失败；已改为可执行命令。
- 原文代码块结构不完整，`docker-compose.yml` 缩进和复制体验不稳定；已拆出独立配置文件 `deploy/docker-compose.yml`。
- AllTalk V2 实际推荐分支为 `alltalkbeta`，原文 `bash start_linux.sh` 更偏向旧式/其他项目入口；本方案改为 AllTalk V2 官方 Docker 镜像 `erew123/alltalk_tts:latest-xtts`。
- 原文只预留 `100 GB` 存储偏紧；本方案建议本地虚拟磁盘和云盘至少 `200 GB`，更稳妥为 `250 GB`。
- 原文只安装 NVIDIA Container Toolkit，没有处理云端宿主机 NVIDIA 驱动；本方案增加云端首启驱动检查与安装脚本。
- Compose GPU 配置已使用 `deploy.resources.reservations.devices`，兼容性优于部分环境不支持的 `gpus: all` 写法。
- 脚本增加了重试机制、超时控制、详细日志输出和完整性验证。
- 新增 Windows 宿主机可用的 PowerShell 资源校验脚本。
- Docker Compose 增加了健康检查、日志卷挂载和服务依赖配置。

### 资源地址校验结果

校验时间：`2026-07-20`。校验方式：`HEAD` 请求或小型元数据 API；没有下载模型、镜像层或源码包。

| 资源                                | 地址/标识                                                                                   | 校验结果                      | 备注                                                |
| :-------------------------------- | :-------------------------------------------------------------------------------------- | :------------------------ | :------------------------------------------------ |
| Docker 安装脚本                       | `https://get.docker.com`                                                                | `HTTP 200`                | 官方脚本，执行前脚本会先 `--dry-run`                          |
| NVIDIA Container Toolkit GPG Key  | `https://nvidia.github.io/libnvidia-container/gpgkey`                                   | `HTTP 200`                | 用于 apt 源签名                                        |
| NVIDIA Container Toolkit apt list | `https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list` | `HTTP 200`                | Ubuntu/Debian 源                                   |
| Qwen 文本模型                         | `Qwen/Qwen2.5-14B-Instruct-AWQ`                                                         | `HTTP 200`，非 gated        | 仓库 SHA：`539535859b135b0244c91f3e59816150c8056698` |
| Qwen 模型分片                         | `model-00001/2/3-of-00003.safetensors`                                                  | `HTTP 200`                | 三个分片合计约 `9.98 GB`                                 |
| XTTS-v2 语音模型                      | `coqui/XTTS-v2`                                                                         | `HTTP 200`，非 gated        | 仓库 SHA：`6c2b0d75eae4b7047358e3b6bd9325f857d43f77` |
| XTTS-v2 主模型                       | `model.pth`                                                                             | `HTTP 200`                | 约 `1.87 GB`                                       |
| vLLM 镜像                           | `vllm/vllm-openai:latest`                                                               | Docker Hub API `HTTP 200` | 当前标签约 `10.24 GB`，digest `sha256:e4f88a...`        |
| SillyTavern 镜像                    | `ghcr.io/sillytavern/sillytavern:latest`                                                | 包页面 `HTTP 200`            | GHCR manifest 入口会先返回 `401` 要求匿名令牌，属正常 registry 流程 |
| AllTalk V2 镜像                     | `erew123/alltalk_tts:latest-xtts`                                                       | Docker Hub API `HTTP 200` | 当前标签约 `19.07 GB`，digest `sha256:6641f...`         |

可重复检查脚本：

- Linux/Ubuntu：`bash scripts/00_validate_resources.sh`
- Windows PowerShell：`.\scripts\00_validate_resources.ps1`

## 1. 总体架构

```mermaid
flowchart LR
  A["本地宿主机<br/>Windows / Linux / macOS"] --> B["Ubuntu 22.04 虚拟机<br/>下载模型与容器镜像"]
  B --> C["RAW / QCOW2 自定义镜像"]
  C --> D["阿里云 OSS"]
  D --> E["阿里云 ECS 自定义镜像"]
  E --> F["A10 GPU 抢占式实例"]
  F --> G["vLLM<br/>OpenAI-compatible LLM API :8000"]
  F --> H["AllTalk V2<br/>TTS API :7851 / 管理页 :7852"]
  F --> I["SillyTavern<br/>Web UI :8080"]
```

### 服务组成

| 服务   | 组件                                                     | 端口             | 说明                        |
| :--- | :----------------------------------------------------- | :------------- | :------------------------ |
| 文本推理 | `vllm/vllm-openai:latest` + `Qwen2.5-14B-Instruct-AWQ` | `8000`         | OpenAI 兼容 API             |
| 语音合成 | `erew123/alltalk_tts:latest-xtts` + XTTS               | `7851`, `7852` | `7851` 为 API，`7852` 为管理页面 |
| 前端交互 | `ghcr.io/sillytavern/sillytavern:latest`               | `8080`         | 角色卡、聊天 UI、TTS 配置          |

### 架构设计原则

1. **本地准备，云端启动**：模型和镜像在本地下载完成，云端只需适配驱动即可启动，避免云端大流量下载。
2. **容器化部署**：所有服务使用 Docker 容器，便于管理和迁移。
3. **GPU 共享**：vLLM 和 AllTalk 共享同一 GPU，通过 `CUDA_VISIBLE_DEVICES` 和显存分配策略避免冲突。
4. **健康检查**：每个服务都配置了健康检查，确保服务就绪后再对外提供访问。

## 2. 环境与资源规格

### 本地宿主机

- 用途：运行虚拟机、转换磁盘、上传 OSS。
- 建议：`8 核 CPU / 32 GB 内存 / 300 GB 可用磁盘`。
- Windows 用户建议安装：VirtualBox 或 VMware、QEMU for Windows、阿里云 OSS Browser 或 `ossutil`。
- 网络：建议使用稳定的网络连接，总下载量约 `40 GB`（模型约 `10 GB`，镜像约 `30 GB`）。

### 本地 Ubuntu 虚拟机

- 系统：`Ubuntu Server 22.04 LTS x86_64`。
- CPU/内存：至少 `4 核 / 8 GB`，建议 `8 核 / 16 GB`。
- 虚拟磁盘：至少 `200 GB`，建议 `250 GB` 动态扩展磁盘。
- 网络：可访问 Docker Hub、GitHub、Hugging Face；国内网络建议准备代理或镜像源。
- 注意：本地虚拟机不需要 GPU，只负责下载和打包。

### 阿里云 GPU 实例

- 推荐规格：`ecs.gn7i-c8g1.2xlarge`，`1 x NVIDIA A10 24 GB`。
- 备选规格：`ecs.gn7i-c8g1.4xlarge`（2 x A10）、`ecs.gn6v-c8g1.2xlarge`（1 x V100）。
- 系统盘/数据盘：至少 `200 GB`，建议 `250 GB`。
- 计费：按量付费 + 抢占式实例；不用时停止实例并启用停机不收费。
- 安全组：先只开放自己的公网 IP，避免 `0.0.0.0/0` 暴露 AI 服务。

### 资源预估

| 资源                 | 大小          | 说明                       |
| :----------------- | :---------- | :----------------------- |
| Qwen2.5-14B-AWQ 模型 | \~10 GB     | 含三个分片和配置文件               |
| vLLM 镜像            | \~10 GB     | CUDA 基础镜像较大              |
| SillyTavern 镜像     | \~2 GB      | Node.js 应用相对较小           |
| AllTalk V2 镜像      | \~19 GB     | 含 XTTS 和相关依赖             |
| 系统与缓存              | \~10 GB     | Ubuntu 系统、Docker、apt 缓存等 |
| **总计**             | **\~51 GB** | 建议预留 200-250 GB 磁盘       |

## 3. 文件结构

本仓库已生成以下可执行资产：

```text
AIModelDeploy/
├─ deploy/
│  └─ docker-compose.yml          # Docker Compose 配置文件
├─ scripts/
│  ├─ 00_validate_resources.sh   # Linux 资源校验脚本（不下载大文件）
│  ├─ 00_validate_resources.ps1  # Windows PowerShell 资源校验脚本
│  ├─ 01_prepare_local_vm.sh     # 本地虚拟机准备脚本（下载模型和镜像）
│  ├─ 02_finalize_local_image.sh # 本地镜像封装前检查与清理脚本
│  └─ 03_cloud_first_boot.sh     # 云端首启配置脚本（驱动安装、服务启动）
└─ doc/
   └─ 语音AI伴侣自建部署方案.md   # 本部署文档
```

在 Ubuntu 虚拟机中建议统一部署目录：

```text
/data/ai-server/
├─ docker-compose.yml             # 运行时 Compose 配置
├─ docker-compose.rendered.yml    # Compose 配置渲染结果（自动生成）
├─ models/
│  └─ qwen2.5-14b-awq/           # Qwen 模型文件
├─ sillytavern/                   # SillyTavern 数据（角色卡、聊天记录等）
├─ alltalk/
│  ├─ voices/                     # 自定义语音样本
│  ├─ outputs/                    # TTS 输出文件
│  └─ models/                     # 额外 TTS 模型
└─ logs/
   ├─ vllm/                       # vLLM 日志
   ├─ sillytavern/                # SillyTavern 日志
   └─ alltalk/                    # AllTalk 日志
```

## 4. 环境一：本地宿主机准备

### Windows 宿主机

1. **安装虚拟机软件**：
   - VirtualBox（免费）：<https://www.virtualbox.org/>
   - VMware Workstation（付费，功能更强）：<https://www.vmware.com/products/workstation-pro.html>
2. **下载 Ubuntu Server 22.04 LTS ISO**：
   - 官方下载：<https://ubuntu.com/download/server>
   - 国内镜像：<https://mirrors.aliyun.com/ubuntu-releases/22.04/>
3. **创建虚拟机**：
   - CPU：`4-8 核`（建议分配物理 CPU 核心的一半）
   - 内存：`8-16 GB`（建议分配物理内存的一半）
   - 磁盘：`200-250 GB`，建议动态扩展（动态扩展只占用实际使用空间）
   - 网络：NAT 或桥接均可（桥接需要宿主机连接路由器）
4. **安装 QEMU**：
   - 如果使用 Chocolatey：`choco install qemu`
   - 或下载 QEMU for Windows：<https://qemu.weilnetz.de/w64/>
   - 安装后把 `qemu-img.exe` 所在目录加入系统 `PATH`
5. **准备阿里云工具**：
   - OSS Browser（图形化上传，适合新手）：<https://help.aliyun.com/document_detail/32193.html>
   - `ossutil`（命令行断点续传，适合大文件）：<https://help.aliyun.com/document_detail/120075.html>
6. **资源校验（可选）**：
   - 在 Windows PowerShell 中执行：
   ```powershell
   cd e:\workdoc\AIModelDeploy
   .\scripts\00_validate_resources.ps1
   ```

### Linux/macOS 宿主机

1. **安装虚拟机软件**：
   - VirtualBox：`sudo apt-get install virtualbox`（Ubuntu/Debian）
   - VMware Fusion（macOS）：<https://www.vmware.com/products/fusion.html>
   - UTM（macOS，免费）：<https://mac.getutm.app/>
2. **安装 QEMU**：
   - Ubuntu/Debian：`sudo apt-get install -y qemu-utils`
   - macOS：`brew install qemu`
3. **准备阿里云 OSS 上传工具**：
   - 安装 `ossutil`：参考官方文档
4. **资源校验（可选）**：
   ```bash
   cd ~/AIModelDeploy
   bash scripts/00_validate_resources.sh
   ```

## 5. 环境二：本地 Ubuntu 虚拟机执行步骤

### 5.1 把仓库复制到虚拟机

**方式 A：从宿主机复制**（适合 Windows 宿主机）：

```bash
scp -r AIModelDeploy user@虚拟机IP:/home/user/AIModelDeploy
```

**方式 B：直接拉取 Git 仓库**（如果仓库已托管在 Git）：

```bash
git clone <你的仓库地址> ~/AIModelDeploy
```

**方式 C：通过共享文件夹**（VirtualBox）：

1. 在 VirtualBox 设置中添加共享文件夹
2. 在虚拟机中挂载：

```bash
sudo mkdir -p /mnt/shared
sudo mount -t vboxsf shared /mnt/shared
cp -r /mnt/shared/AIModelDeploy ~/AIModelDeploy
```

进入目录并赋予脚本执行权限：

```bash
cd ~/AIModelDeploy
chmod +x scripts/*.sh
```

### 5.2 先校验资源地址，不下载大文件

```bash
bash scripts/00_validate_resources.sh
```

**脚本功能说明**：

- 检查 Docker 安装脚本、NVIDIA 工具包源、模型页面等基础资源
- 校验 HuggingFace 模型元数据 API 和 Docker Hub 镜像标签 API
- 检查 Qwen 和 XTTS-v2 的关键文件是否可访问
- 每个请求最多重试 2 次，超时时间 15 秒
- **不会下载任何大文件**，仅做 HEAD 请求或小型 JSON API 请求

**预期输出**：核心资源返回 `HTTP=200`；部分 API 可能返回 `HTTP 401/403`（需要认证），属正常现象。

### 5.3 下载模型与镜像

该步骤会下载大资源，确认磁盘空间充足后执行：

```bash
DOWNLOAD_LARGE=1 bash scripts/01_prepare_local_vm.sh
```

**脚本功能说明**：

1. **磁盘空间检查**：确保至少有 150 GB 可用空间
2. **安装基础工具**：ca-certificates、curl、git、gnupg、python3-pip、qemu-utils、tmux、htop
3. **安装 Docker Engine**：使用官方脚本安装，自动加入 docker 用户组
4. **安装 NVIDIA Container Toolkit**：配置 apt 源，安装 toolkit，配置 Docker GPU Runtime
5. **创建部署目录结构**：创建 `/data/ai-server` 及子目录
6. **安装 Hugging Face CLI**：用于下载模型
7. **下载 Qwen2.5-14B-AWQ 模型**：使用 `huggingface-cli download`，支持断点续传
8. **预拉取容器镜像**：vLLM、SillyTavern、AllTalk V2
9. **校验 Compose 配置**：确保 docker-compose.yml 格式正确
10. **验证完整性**：检查模型文件和镜像是否存在

**注意事项**：

- 总下载量约 40 GB，根据网络速度可能需要 1-3 小时
- 下载过程中如果中断，可以重新执行脚本，会自动续传
- 每个下载命令最多重试 3 次
- 如果 Docker 刚安装完，建议退出 SSH/终端后重新登录一次，让用户组权限生效

### 5.4 本地封装前检查

```bash
bash scripts/02_finalize_local_image.sh
```

**脚本功能说明**：

1. **检查部署目录结构**：确保所有必要目录存在
2. **检查关键文件**：确保模型文件和配置文件完整
3. **检查容器镜像**：确保三个镜像都已拉取
4. **校验 Compose 配置**：确保配置格式正确
5. **安装/启用 cloud-init**：确保导入阿里云后可自动适配网络
6. **配置 cloud-init**：添加阿里云数据源配置
7. **清理机器身份与临时文件**：
   - 重置 `machine-id`
   - 清理 apt 缓存、临时文件、日志
   - 删除 SSH 密钥（避免克隆后密钥冲突）
   - 清理用户历史记录
   - 清理 Docker 构建缓存
8. **释放空闲块**：运行 `fstrim` 缩小 RAW 镜像体积
9. **显示磁盘使用情况**：确认最终磁盘占用

完成后关机：

```bash
sudo shutdown -h now
```

**重要提醒**：

- 关机后不要再启动虚拟机，否则会重新生成 `machine-id` 等身份信息
- 转换前确保虚拟机已完全关闭，否则会损坏磁盘文件

## 6. 环境三：宿主机转换磁盘并上传阿里云

### 6.1 找到虚拟磁盘文件

常见格式和位置：

| 虚拟机软件      | 文件格式     | 默认位置                                                  |
| :--------- | :------- | :---------------------------------------------------- |
| VirtualBox | `.vdi`   | `C:\Users\<用户名>\VirtualBox VMs\<虚拟机名>\`               |
| VMware     | `.vmdk`  | `C:\Users\<用户名>\Documents\Virtual Machines\<虚拟机名>\`   |
| UTM/QEMU   | `.qcow2` | `~/Library/Containers/com.utmapp.UTM/Data/Documents/` |

### 6.2 转换为 RAW

**Windows PowerShell 示例**（VirtualBox VDI）：

```powershell
qemu-img.exe convert -p -f vdi -O raw "D:\VMs\ai-ubuntu\ai-ubuntu.vdi" "D:\VMs\aliyun-ai-server.raw"
```

**Windows PowerShell 示例**（VMware VMDK）：

```powershell
qemu-img.exe convert -p -f vmdk -O raw "D:\VMs\ai-ubuntu\disk.vmdk" "D:\VMs\aliyun-ai-server.raw"
```

**Linux/macOS 示例**：

```bash
qemu-img convert -p -f vdi -O raw ~/VMs/ai-ubuntu/ai-ubuntu.vdi ~/VMs/aliyun-ai-server.raw
```

**参数说明**：

- `-p`：显示转换进度
- `-f`：指定源格式
- `-O`：指定目标格式（RAW）

**检查源格式**（不确定时）：

```bash
qemu-img info <虚拟磁盘文件>
```

**转换时间预估**：根据磁盘大小和宿主机性能，可能需要 10-30 分钟。

### 6.3 上传到 OSS

1. **登录阿里云控制台**：<https://oss.console.aliyun.com/>
2. **创建 Bucket**：
   - 区域：建议与 ECS 目标区域一致（如 `cn-hangzhou`）
   - 存储类型：标准存储
   - 读写权限：私有（仅自己可访问）
3. **上传文件**：
   - 使用 OSS Browser：拖拽 `aliyun-ai-server.raw` 到 Bucket
   - 使用 ossutil：`ossutil cp aliyun-ai-server.raw oss://<bucket-name>/`
4. **记录文件路径**：导入镜像时会用到，格式为 `oss://<bucket-name>/aliyun-ai-server.raw`

**注意事项**：

- RAW 文件大小约等于虚拟磁盘分配大小（200-250 GB）
- 上传时间取决于网络速度，建议使用支持断点续传的工具
- 上传完成后不要删除 OSS 上的文件，导入镜像时需要读取

### 6.4 导入自定义镜像

在阿里云控制台：

1. 进入 **ECS** → **镜像** → **自定义镜像** → **导入镜像**
2. **镜像类型**：选择 Linux
3. **发行版**：选择 Ubuntu
4. **架构**：选择 `x86_64`
5. **镜像文件**：选择刚上传到 OSS 的 RAW 文件路径
6. **系统盘大小**：输入虚拟磁盘实际大小（如 250 GB）
7. **按控制台提示授权 ECS 读取 OSS**：需要创建 RAM 角色并授权
8. **等待镜像导入完成**：根据镜像大小，可能需要 10-30 分钟

**导入注意事项**：

- 确保 OSS Bucket 与 ECS 目标区域一致
- 导入过程中不要删除 OSS 上的源文件
- 导入完成后可以删除 OSS 上的源文件以节省存储费用

## 7. 环境四：阿里云 GPU 实例首启

### 7.1 创建实例

**登录阿里云 ECS 控制台**：<https://ecs.console.aliyun.com/>

**实例配置**：

| 配置项   | 建议值                     | 说明                        |
| :---- | :---------------------- | :------------------------ |
| 计费方式  | 按量付费 + 抢占式实例            | 成本最低，适合临时使用               |
| 实例规格  | `ecs.gn7i-c8g1.2xlarge` | 1 x NVIDIA A10 24 GB，性价比高 |
| 镜像    | 自定义镜像（刚导入的镜像）           | 使用打包好的镜像，避免重新下载           |
| 系统盘   | 250 GB 高效云盘             | 与自定义镜像大小一致                |
| 公网 IP | 按需分配                    | 选择固定带宽或按流量计费              |
| 安全组   | 自定义安全组                  | 只开放必要端口                   |

**安全组配置**（入方向）：

| 端口   | 协议  | 来源           | 说明                 |
| :--- | :-- | :----------- | :----------------- |
| 22   | TCP | 你的公网 IP      | SSH 远程登录           |
| 8080 | TCP | 你的公网 IP      | SillyTavern Web UI |
| 7851 | TCP | 你的公网 IP      | AllTalk TTS API    |
| 7852 | TCP | 你的公网 IP      | AllTalk 管理页面       |
| 8000 | TCP | 127.0.0.1/32 | vLLM API，仅允许本机访问   |

> **安全建议**：不要使用 `0.0.0.0/0` 作为来源，避免 AI 服务暴露在公网上被恶意访问。

### 7.2 首次登录并配置

```bash
ssh root@你的阿里云公网IP

# 安装 git（如果未安装）
apt-get update && apt-get install -y git

# 克隆部署仓库
git clone https://github.com/your-username/AIModelDeploy.git /opt/AIModelDeploy

# 进入仓库目录并运行首启脚本
cd /opt/AIModelDeploy
bash scripts/03_cloud_first_boot.sh
```

**脚本功能说明**：

1. **系统环境检查**：显示当前用户、操作系统、内核版本
2. **GPU 硬件检查**：使用 `lspci` 检查 NVIDIA GPU 是否存在
3. **NVIDIA 驱动检查与安装**：
   - 如果已安装 `nvidia-smi`，显示 GPU 信息
   - 如果未安装，自动安装推荐的 NVIDIA 驱动（约 10-30 分钟）
   - 安装完成后提示重启实例
4. **Docker GPU Runtime 配置**：
   - 配置 `nvidia-ctk runtime`
   - 重启 Docker 服务
   - 测试 Docker GPU 运行时是否正常
5. **检查部署目录**：确保 `/data/ai-server` 存在
6. **启动 AI 服务**：执行 `docker compose up -d`
7. **服务状态检查**：显示容器运行状态
8. **等待服务就绪**：等待 vLLM、SillyTavern、AllTalk 启动完成
9. **验证服务**：检查各服务 API 是否正常响应

**如果脚本提示需要重启**：

```bash
sudo reboot
```

重启后再次执行：

```bash
cd /opt/AIModelDeploy
bash scripts/03_cloud_first_boot.sh
```

### 7.3 验证服务

**在云服务器上执行**：

```bash
# 检查 vLLM API
curl http://127.0.0.1:8000/v1/models

# 检查容器状态
docker compose -f /data/ai-server/docker-compose.yml ps

# 查看日志
docker logs --tail=100 vllm_backend
docker logs --tail=100 alltalk_tts
docker logs --tail=100 sillytavern_ui
```

**在浏览器访问**：

| 服务          | 地址                      | 说明           |
| :---------- | :---------------------- | :----------- |
| SillyTavern | `http://你的阿里云公网IP:8080` | 聊天 UI        |
| AllTalk API | `http://你的阿里云公网IP:7851` | TTS API 健康检查 |
| AllTalk 管理页 | `http://你的阿里云公网IP:7852` | 语音管理页面       |

## 8. SillyTavern 前端配置

### 8.1 LLM 后端配置

在 SillyTavern 中：

1. 点击右上角 **Settings**（齿轮图标）
2. 进入 **Model** 页面
3. **API 类型**：选择 `OpenAI-compatible` 或 `OpenAI`
4. **API URL**：填写 `http://vllm:8000/v1`
5. **模型名**：填写 `qwen2.5-14b-awq`
6. **API Key**：可以填写任意字符串（vLLM 不需要认证）
7. 点击 **Connect** 连接

> **如果容器服务名不生效**：可以改为 `http://127.0.0.1:8000/v1`（在宿主机上访问）

**推荐参数**：

| 参数                 | 值        | 说明             |
| :----------------- | :------- | :------------- |
| Context Length     | 4096     | 上下文窗口大小        |
| Temperature        | 0.7-0.9  | 生成随机性（越高越随机）   |
| Top P              | 0.8-0.95 | 核采样概率          |
| Max Tokens         | 512-1024 | 单次生成最大 token 数 |
| Repetition Penalty | 1.05-1.1 | 重复惩罚           |

### 8.2 TTS 后端配置

在 SillyTavern 中：

1. 点击右上角 **Extensions**（扩展图标）
2. 找到并启用 **TTS** 扩展
3. 进入 TTS 设置页面
4. **Provider**：选择 `AllTalk`
5. **API URL**：填写 `http://alltalk:7851`
6. **Voice**：选择或上传语音样本

> **如果容器服务名不生效**：可以改为 `http://127.0.0.1:7851`

### 8.3 语音样本上传

1. 访问 AllTalk 管理页：`http://你的阿里云公网IP:7852`
2. 上传自定义语音样本（支持 `.wav`、`.mp3` 格式）
3. 在 SillyTavern 的 TTS 设置中选择上传的语音

## 9. 运维与成本控制

### 9.1 常用命令

```bash
cd /data/ai-server

# 启动服务
docker compose up -d

# 查看状态
docker compose ps

# 查看所有日志（实时）
docker compose logs -f --tail=200

# 查看单个服务日志
docker compose logs -f --tail=200 vllm
docker compose logs -f --tail=200 sillytavern
docker compose logs -f --tail=200 alltalk

# 停止服务
docker compose down

# 重启服务
docker compose restart

# 更新镜像（不更新模型）
docker compose pull
docker compose up -d

# 查看磁盘使用
df -h /data/ai-server

# 查看 GPU 使用
nvidia-smi
```

### 9.2 数据备份

**重点备份目录**：

| 目录                                | 内容          | 备份频率 |
| :-------------------------------- | :---------- | :--- |
| `/data/ai-server/sillytavern`     | 角色卡、聊天记录、配置 | 每日   |
| `/data/ai-server/alltalk/voices`  | 自定义语音样本     | 每周   |
| `/data/ai-server/alltalk/outputs` | TTS 输出文件    | 按需   |
| `/data/ai-server/alltalk/models`  | 额外 TTS 模型   | 按需   |

**备份示例**：

```bash
# 创建备份目录
mkdir -p /data/ai-server/backups

# 备份到本地
tar -czf /data/ai-server/backups/ai-server-backup-$(date +%F).tar.gz \
  /data/ai-server/sillytavern \
  /data/ai-server/alltalk/voices \
  /data/ai-server/alltalk/outputs

# 备份到 OSS（需要安装 ossutil）
ossutil cp /data/ai-server/backups/ai-server-backup-$(date +%F).tar.gz oss://<bucket-name>/backups/
```

### 9.3 省钱策略

1. **使用抢占式实例**：价格比按量付费低 50-70%，但可能被回收
2. **停机不收费**：不使用时停止实例并选择"停机不收费"，避免支付实例费（云盘仍收费）
3. **定期快照**：对系统盘创建快照，实例被回收后可快速恢复
4. **清理不需要的资源**：删除旧的备份文件、未使用的容器镜像
5. **选择合适的规格**：根据实际需求选择 GPU 规格，A10 24 GB 对大多数场景已足够

### 9.4 性能监控

```bash
# GPU 使用率监控
watch -n 1 nvidia-smi

# 系统资源监控
htop

# Docker 资源使用
docker stats
```

## 10. 故障排查

### 10.1 `nvidia-smi` 不存在或报错

**问题原因**：NVIDIA 驱动未安装或版本不兼容

**解决方案**：

```bash
bash scripts/03_cloud_first_boot.sh
```

如果脚本安装驱动后提示重启：

```bash
sudo reboot
```

重启后再次执行脚本。

### 10.2 vLLM 显存不足

**问题表现**：vLLM 容器启动失败，日志显示 "CUDA out of memory"

**解决方案**：

编辑 `/data/ai-server/docker-compose.yml`，调整以下参数：

```yaml
command:
  - --max-model-len
  - "2048"        # 从 4096 降到 2048
  - --gpu-memory-utilization
  - "0.55"        # 从 0.62 降到 0.55
```

然后重启服务：

```bash
cd /data/ai-server
docker compose up -d
```

### 10.3 Hugging Face 下载慢或中断

**解决方案**：

1. **重新执行脚本**：`huggingface-cli download` 支持断点续传

```bash
DOWNLOAD_LARGE=1 bash scripts/01_prepare_local_vm.sh
```

1. **设置环境变量加速**：

```bash
export HF_ENDPOINT=https://hf-mirror.com
DOWNLOAD_LARGE=1 bash scripts/01_prepare_local_vm.sh
```

1. **使用代理**：

```bash
export HTTP_PROXY=http://your-proxy:port
export HTTPS_PROXY=http://your-proxy:port
DOWNLOAD_LARGE=1 bash scripts/01_prepare_local_vm.sh
```

### 10.4 Docker Hub / GHCR 拉取慢

**解决方案**：

1. **使用国内镜像源**：

```bash
echo '{
  "registry-mirrors": ["https://docker.m.daocloud.io", "https://docker.1panel.live"]
}' | sudo tee /etc/docker/daemon.json
sudo systemctl restart docker
```

1. **使用代理**：

```bash
export HTTP_PROXY=http://your-proxy:port
export HTTPS_PROXY=http://your-proxy:port
sudo docker pull vllm/vllm-openai:latest
```

1. **选择网络更好的时段**：夜间或凌晨网络通常更稳定

### 10.5 SillyTavern 无法连接 vLLM

**问题表现**：SillyTavern 显示 "Connection failed" 或 "Model not found"

**解决方案**：

1. **检查 vLLM 是否正常运行**：

```bash
curl http://127.0.0.1:8000/v1/models
```

1. **检查网络连接**：

```bash
docker exec -it sillytavern_ui curl http://vllm:8000/v1/models
```

1. **确认模型名**：确保 SillyTavern 中填写的模型名为 `qwen2.5-14b-awq`
2. **检查防火墙**：确保容器之间的网络通信未被阻止

### 10.6 AllTalk TTS 生成失败

**问题表现**：TTS 请求返回错误或超时

**解决方案**：

1. **检查 AllTalk 日志**：

```bash
docker logs --tail=100 alltalk_tts
```

1. **检查 GPU 显存**：确保有足够显存供 AllTalk 使用

```bash
nvidia-smi
```

1. **测试 TTS API**：

```bash
curl -X POST http://127.0.0.1:7851/tts \
  -H "Content-Type: application/json" \
  -d '{"text": "Hello, world!", "speaker": "default", "language": "en"}'
```

### 10.7 容器启动后立即退出

**问题表现**：`docker compose ps` 显示容器状态为 `Exited`

**解决方案**：

1. **查看容器日志**：

```bash
docker logs <容器名>
```

1. **常见原因**：
   - 显存不足：调整 vLLM 或 AllTalk 的显存参数
   - 配置错误：检查 docker-compose.yml 格式
   - 文件权限：确保挂载目录权限正确

### 10.8 阿里云实例无法启动

**问题表现**：实例状态为 "启动中" 或 "异常"

**解决方案**：

1. **检查自定义镜像**：确保镜像导入时没有报错
2. **检查云盘大小**：确保云盘大小不小于自定义镜像大小
3. **检查实例规格**：确保选择的规格支持自定义镜像
4. **查看系统日志**：在 ECS 控制台查看实例启动日志

## 11. 性能调优建议

### 11.1 vLLM 参数调优

| 参数                         | 说明        | 建议值                         |
| :------------------------- | :-------- | :-------------------------- |
| `--max-model-len`          | 上下文窗口大小   | 2048-8192（根据显存调整）           |
| `--gpu-memory-utilization` | GPU 显存使用率 | 0.55-0.80（A10 24GB 建议 0.62） |
| `--quantization`           | 量化方式      | awq（已配置）                    |
| `--num-gpu-blocks`         | GPU 块数量   | 自动计算                        |
| `--num-cpu-blocks`         | CPU 块数量   | 建议为 GPU 块的 2-4 倍            |

### 11.2 AllTalk 参数调优

**环境变量配置**（在 docker-compose.yml 中）：

| 变量                            | 说明       | 建议值           |
| :---------------------------- | :------- | :------------ |
| `ALLTALK_VOICE_SAMPLE_RATE`   | 语音采样率    | 22050 或 44100 |
| `ALLTALK_VOICE_OUTPUT_FORMAT` | 输出格式     | wav 或 mp3     |
| `ALLTALK_GPU_MEMORY_LIMIT`    | GPU 显存限制 | 根据可用显存调整      |

### 11.3 Docker 资源限制

**在 docker-compose.yml 中添加资源限制**：

```yaml
deploy:
  resources:
    limits:
      cpus: "4.0"
      memory: "16G"
```

## 12. 安全建议

1. **不要暴露服务到公网**：安全组只允许自己的 IP 访问
2. **定期更新镜像**：使用 `docker compose pull` 更新到最新版本
3. **不要存储敏感信息**：避免在配置文件或日志中存储 API Key、密码等
4. **启用防火墙**：在实例上启用 `ufw` 或 `firewalld`
5. **定期备份数据**：防止数据丢失

## 13. 执行顺序总表

| 阶段 | 环境            | 执行动作                                                   | 预计时间     |
| :- | :------------ | :----------------------------------------------------- | :------- |
| 1  | 本地宿主机         | 安装虚拟机软件、QEMU、OSS 上传工具                                  | 30 分钟    |
| 2  | 本地 Ubuntu 虚拟机 | `bash scripts/00_validate_resources.sh`                | 5 分钟     |
| 3  | 本地 Ubuntu 虚拟机 | `DOWNLOAD_LARGE=1 bash scripts/01_prepare_local_vm.sh` | 1-3 小时   |
| 4  | 本地 Ubuntu 虚拟机 | `bash scripts/02_finalize_local_image.sh`，然后关机         | 10 分钟    |
| 5  | 本地宿主机         | `qemu-img convert` 转 RAW                               | 10-30 分钟 |
| 6  | 阿里云控制台        | 上传 OSS，导入自定义镜像                                         | 30-60 分钟 |
| 7  | 阿里云控制台        | 创建 A10 GPU 抢占式实例                                       | 5 分钟     |
| 8  | 阿里云实例         | `bash scripts/03_cloud_first_boot.sh`（含驱动安装可能需重启）      | 10-40 分钟 |
| 9  | 浏览器           | 配置 SillyTavern 的 LLM 和 TTS                             | 10 分钟    |

**总计预计时间**：2-6 小时（主要取决于网络速度和驱动安装时间）
