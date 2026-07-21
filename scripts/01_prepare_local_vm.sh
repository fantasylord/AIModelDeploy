#!/usr/bin/env bash
set -Eeuo pipefail

AI_ROOT="${AI_ROOT:-/data/ai-server}"
QWEN_MODEL_ID="${QWEN_MODEL_ID:-philbert440/Qwen3.6-27B-Uncensored-Aggressive-W4A16-AWQ}"
QWEN_LOCAL_DIR="${QWEN_LOCAL_DIR:-${AI_ROOT}/models/qwen3.6-27b-aggressive-awq}"

if [[ "${DOWNLOAD_LARGE:-}" != "1" ]]; then
  echo "这个脚本会下载大模型和容器镜像。确认执行请使用："
  echo "  DOWNLOAD_LARGE=1 bash scripts/01_prepare_local_vm.sh"
  exit 2
fi

REQUIRE_CMD() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "错误：缺少命令 $1"
    exit 1
  fi
}

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." >/dev/null 2>&1 && pwd)"

check_disk_space() {
  local required_gb="$1"
  local path="$2"
  local available_gb
  available_gb="$(df -BG "$path" | tail -1 | awk '{print $4}' | sed 's/G//')"
  if [[ "$available_gb" -lt "$required_gb" ]]; then
    echo "错误：磁盘空间不足。需要至少 ${required_gb}GB，当前可用 ${available_gb}GB。"
    exit 1
  fi
}

retry_command() {
  local max_retries="$1"
  shift
  local attempt=1
  while [ "$attempt" -le "$max_retries" ]; do
    if "$@"; then
      return 0
    fi
    if [ "$attempt" -lt "$max_retries" ]; then
      echo "命令失败，等待 10 秒后重试 ($attempt/$max_retries)..."
      sleep 10
    fi
    attempt=$((attempt + 1))
  done
  echo "命令失败，已达最大重试次数 ($max_retries)。"
  return 1
}

echo "== 检查磁盘空间 =="
check_disk_space 180 "${AI_ROOT}"
echo "磁盘空间检查通过。"

echo
echo "== 安装基础工具 =="
REQUIRE_CMD sudo
sudo apt-get update -y
sudo apt-get install -y ca-certificates curl git gnupg lsb-release python3-pip qemu-utils tmux htop

echo
echo "== 安装 Docker Engine 与 Compose 插件 =="
if ! command -v docker >/dev/null 2>&1; then
  echo "下载 Docker 安装脚本..."
  retry_command 3 curl -fsSL https://get.docker.com -o /tmp/get-docker.sh
  echo "执行 Docker 安装脚本..."
  sh /tmp/get-docker.sh --dry-run
  sudo sh /tmp/get-docker.sh
  echo "将当前用户加入 docker 组..."
  sudo usermod -aG docker "$USER"
  echo "Docker 安装完成。"
else
  echo "Docker 已存在，跳过安装。"
fi

echo
echo "== 安装 NVIDIA Container Toolkit =="
echo "添加 NVIDIA GPG 密钥..."
retry_command 3 curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey \
  | sudo gpg --dearmor -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg

echo "添加 NVIDIA apt 源..."
retry_command 3 curl -fsSL https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list \
  | sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' \
  | sudo tee /etc/apt/sources.list.d/nvidia-container-toolkit.list >/dev/null

sudo apt-get update -y
echo "安装 NVIDIA Container Toolkit..."
sudo apt-get install -y nvidia-container-toolkit

echo "配置 Docker GPU Runtime..."
sudo nvidia-ctk runtime configure --runtime=docker
sudo systemctl restart docker
echo "NVIDIA Container Toolkit 安装完成。"

echo
echo "== 创建部署目录结构 =="
sudo mkdir -p \
  "${AI_ROOT}/models" \
  "${AI_ROOT}/sillytavern" \
  "${AI_ROOT}/alltalk/voices" \
  "${AI_ROOT}/alltalk/outputs" \
  "${AI_ROOT}/alltalk/models" \
  "${AI_ROOT}/logs"
sudo chown -R "$USER:$USER" "${AI_ROOT}"

echo "复制 docker-compose.yml..."
cp "${REPO_ROOT}/deploy/docker-compose.yml" "${AI_ROOT}/docker-compose.yml"
echo "目录结构创建完成。"

echo
echo "== 安装 Hugging Face CLI =="
echo "升级 pip..."
python3 -m pip install --user -U pip
echo "安装 huggingface_hub..."
python3 -m pip install --user -U "huggingface_hub[cli]"
export PATH="${HOME}/.local/bin:${PATH}"
REQUIRE_CMD huggingface-cli
echo "Hugging Face CLI 安装完成。"

echo
echo "== 下载 Qwen3.6-27B-Aggressive-AWQ 模型 =="
echo "目标目录: ${QWEN_LOCAL_DIR}"
echo "预计大小: ~18 GB"
echo "下载可能需要较长时间，请耐心等待..."
retry_command 3 huggingface-cli download "${QWEN_MODEL_ID}" \
  --local-dir "${QWEN_LOCAL_DIR}" \
  --local-dir-use-symlinks False \
  --resume-download
echo "Qwen3.6-27B-Aggressive-AWQ 模型下载完成。"

echo
echo "== 预拉取容器镜像 =="

echo "1/3 拉取 vLLM 镜像 (约 10 GB)..."
retry_command 3 sudo docker pull vllm/vllm-openai:latest

echo "2/3 拉取 SillyTavern 镜像..."
retry_command 3 sudo docker pull ghcr.io/sillytavern/sillytavern:latest

echo "3/3 拉取 AllTalk V2 镜像 (约 19 GB)..."
retry_command 3 sudo docker pull erew123/alltalk_tts:latest-xtts

echo "容器镜像拉取完成。"

echo
echo "== 校验 Compose 配置 =="
sudo docker compose -f "${AI_ROOT}/docker-compose.yml" config >/tmp/ai-server-compose.rendered.yml
sudo cp /tmp/ai-server-compose.rendered.yml "${AI_ROOT}/docker-compose.rendered.yml"
echo "Compose 配置校验通过。"

echo
echo "== 验证模型文件完整性 =="
echo "检查 Qwen3.6-27B-Aggressive-AWQ 模型关键文件..."
QWEN_REQUIRED_FILES=(
  "model.safetensors.index.json"
  "tokenizer.json"
  "config.json"
)
for file in "${QWEN_REQUIRED_FILES[@]}"; do
  if [[ -f "${QWEN_LOCAL_DIR}/${file}" ]]; then
    echo "  ✓ ${file}"
  else
    echo "  ✗ ${file} 缺失"
    exit 1
  fi
done
echo "检查模型分片文件..."
if ls "${QWEN_LOCAL_DIR}/model-00001-of-"*.safetensors >/dev/null 2>&1; then
  echo "  ✓ 模型分片文件存在"
else
  echo "  ✗ 模型分片文件缺失"
  exit 1
fi
echo "模型文件完整性检查通过。"

echo
echo "== 验证容器镜像 =="
IMAGES=(
  "vllm/vllm-openai:latest"
  "ghcr.io/sillytavern/sillytavern:latest"
  "erew123/alltalk_tts:latest-xtts"
)
for image in "${IMAGES[@]}"; do
  if sudo docker image inspect "$image" >/dev/null 2>&1; then
    echo "  ✓ $image"
  else
    echo "  ✗ $image 缺失"
    exit 1
  fi
done
echo "容器镜像验证通过。"

echo
echo "========================================"
echo "本地准备完成！"
echo "========================================"
echo ""
echo "重要提示："
echo "1. 若刚安装 Docker，请退出并重新登录一次，让 docker 用户组生效"
echo "2. 下一步：运行 scripts/02_finalize_local_image.sh，然后关机"
echo "3. 关机后在宿主机转换磁盘镜像为 RAW 格式"
echo ""
echo "已下载资源清单："
echo "  - Qwen3.6-27B-Uncensored-Aggressive-W4A16-AWQ 模型: ${QWEN_LOCAL_DIR}"
echo "  - vLLM 容器镜像: vllm/vllm-openai:latest"
echo "  - SillyTavern 容器镜像: ghcr.io/sillytavern/sillytavern:latest"
echo "  - AllTalk V2 容器镜像: erew123/alltalk_tts:latest-xtts"
echo "  - Compose 配置: ${AI_ROOT}/docker-compose.yml"