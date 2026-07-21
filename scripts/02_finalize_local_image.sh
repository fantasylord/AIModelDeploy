#!/usr/bin/env bash
set -Eeuo pipefail

AI_ROOT="${AI_ROOT:-/data/ai-server}"
QWEN_LOCAL_DIR="${QWEN_LOCAL_DIR:-${AI_ROOT}/models/qwen3.6-27b-aggressive-awq}"

echo "== 本地镜像封装前检查 =="

echo
echo "--- 检查部署目录结构 ---"
CHECK_DIRS=(
  "${AI_ROOT}"
  "${AI_ROOT}/models"
  "${AI_ROOT}/sillytavern"
  "${AI_ROOT}/alltalk/voices"
  "${AI_ROOT}/alltalk/outputs"
  "${AI_ROOT}/alltalk/models"
  "${AI_ROOT}/logs"
)
for dir in "${CHECK_DIRS[@]}"; do
  if [[ -d "$dir" ]]; then
    echo "  ✓ $dir"
  else
    echo "  ✗ $dir 缺失"
    exit 1
  fi
done

echo
echo "--- 检查关键文件 ---"
CHECK_FILES=(
  "${AI_ROOT}/docker-compose.yml"
  "${QWEN_LOCAL_DIR}/model.safetensors.index.json"
  "${QWEN_LOCAL_DIR}/tokenizer.json"
  "${QWEN_LOCAL_DIR}/config.json"
)
for file in "${CHECK_FILES[@]}"; do
  if [[ -f "$file" ]]; then
    echo "  ✓ $file"
  else
    echo "  ✗ $file 缺失"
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

echo
echo "--- 检查容器镜像 ---"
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

echo
echo "--- 校验 Compose 配置 ---"
if sudo docker compose -f "${AI_ROOT}/docker-compose.yml" config >/dev/null; then
  echo "  ✓ docker-compose.yml 配置正确"
else
  echo "  ✗ docker-compose.yml 配置错误"
  exit 1
fi

echo
echo "== 安装/启用 cloud-init =="
echo "确保导入阿里云后可自动适配网络..."
sudo apt-get update -y
sudo apt-get install -y cloud-init cloud-utils-growpart
sudo systemctl enable cloud-init
sudo systemctl enable cloud-init-local
sudo systemctl enable cloud-config
sudo systemctl enable cloud-final
echo "cloud-init 配置完成。"

echo
echo "== 配置 cloud-init =="
cat <<EOF | sudo tee /etc/cloud/cloud.cfg.d/90-aliyun.cfg >/dev/null
datasource_list: [ AliYun, None ]
datasource:
  AliYun:
    metadata_urls: [ 'http://100.100.100.200/latest/meta-data' ]
EOF
echo "阿里云 cloud-init 配置完成。"

echo
echo "== 清理机器身份与临时文件 =="

echo "清理 cloud-init 日志..."
sudo cloud-init clean --logs || true

echo "重置 machine-id..."
sudo truncate -s 0 /etc/machine-id
sudo rm -f /var/lib/dbus/machine-id
sudo ln -sf /etc/machine-id /var/lib/dbus/machine-id

echo "清理 apt 缓存..."
sudo apt-get clean

echo "清理临时文件..."
sudo rm -rf /tmp/* /var/tmp/* /var/log/*.log /var/log/*.gz /var/log/apt/*.log /var/log/apt/*.gz

echo "清理 SSH 密钥..."
sudo rm -f /etc/ssh/ssh_host_*_key /etc/ssh/ssh_host_*_key.pub

echo "清理用户历史记录..."
history -c || true
for user_home in /home/*; do
  sudo rm -f "${user_home}/.bash_history" "${user_home}/.ssh/known_hosts"
done
sudo rm -f /root/.bash_history /root/.ssh/known_hosts

echo "清理 Docker 构建缓存..."
sudo docker system prune -af --volumes || true

echo "身份与临时文件清理完成。"

echo
echo "== 释放空闲块，缩小 RAW/上传体积 =="
echo "运行 fstrim..."
sudo fstrim -av || true

echo
echo "== 检查磁盘使用情况 =="
echo "当前磁盘使用："
df -h "${AI_ROOT}"

echo
echo "========================================"
echo "本地镜像封装前检查完成！"
echo "========================================"
echo ""
echo "下一步操作："
echo "1. 执行关机命令：sudo shutdown -h now"
echo "2. 在宿主机使用 qemu-img 转换磁盘为 RAW 格式"
echo "3. 上传 RAW 文件到阿里云 OSS"
echo "4. 在阿里云控制台导入自定义镜像"
echo ""
echo "警告："
echo "- 关机后不要再启动虚拟机，否则会重新生成 machine-id 等身份信息"
echo "- 转换前确保虚拟机已完全关闭，否则会损坏磁盘文件"