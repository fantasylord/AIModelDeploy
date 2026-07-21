#!/usr/bin/env bash
set -Eeuo pipefail

AI_ROOT="${AI_ROOT:-/data/ai-server}"

REQUIRE_CMD() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "错误：缺少命令 $1"
    exit 1
  fi
}

wait_for_service() {
  local name="$1"
  local port="$2"
  local max_wait="$3"
  local wait_interval=5
  local waited=0

  echo "等待 $name 服务启动..."
  while [ "$waited" -lt "$max_wait" ]; do
    if curl -sS "http://127.0.0.1:$port" >/dev/null 2>&1; then
      echo "  ✓ $name 服务已启动 (端口 $port)"
      return 0
    fi
    echo "  等待中 ($waited/${max_wait}s)..."
    sleep "$wait_interval"
    waited=$((waited + wait_interval))
  done
  echo "  ✗ $name 服务启动超时"
  return 1
}

echo "========================================"
echo "阿里云 GPU 实例首启配置脚本"
echo "========================================"

echo
echo "== 检查系统环境 =="
echo "当前用户: $(whoami)"
echo "操作系统: $(lsb_release -d | cut -f2)"
echo "内核版本: $(uname -r)"

echo
echo "== 检查 GPU 硬件 =="
lspci | grep -i nvidia || echo "未检测到 NVIDIA GPU"

echo
echo "== GPU/驱动检查 =="
if command -v nvidia-smi >/dev/null 2>&1; then
  echo "检测到 nvidia-smi，显示 GPU 信息..."
  nvidia-smi
else
  echo "未检测到 nvidia-smi，开始安装 NVIDIA 驱动。"
  echo "这可能需要 10-30 分钟，请耐心等待..."
  
  sudo apt-get update -y
  sudo apt-get install -y ubuntu-drivers-common
  
  echo "自动检测推荐的 GPU 驱动..."
  ubuntu-drivers devices
  
  echo "安装推荐的 NVIDIA 驱动..."
  if ! sudo ubuntu-drivers install --gpgpu; then
    echo "自动安装失败，尝试手动安装最新稳定版本..."
    sudo apt-get install -y nvidia-driver-550-server nvidia-utils-550-server
  fi
  
  echo "驱动安装完成。需要重启实例使驱动生效。"
  echo ""
  echo "请执行：sudo reboot"
  echo "重启后重新运行本脚本：bash scripts/03_cloud_first_boot.sh"
  exit 10
fi

echo
echo "== 检查 NVIDIA 驱动版本 =="
nvidia-smi --query-gpu=gpu_name,driver_version,memory.total --format=csv,noheader
echo "驱动检查通过。"

echo
echo "== Docker GPU Runtime 检查与配置 =="
echo "配置 Docker GPU Runtime..."
sudo nvidia-ctk runtime configure --runtime=docker
sudo systemctl restart docker

echo "测试 Docker GPU 运行时..."
if sudo docker run --rm --gpus all nvidia/cuda:12.4.1-base-ubuntu22.04 nvidia-smi >/dev/null; then
  echo "  ✓ Docker GPU Runtime 配置正确"
else
  echo "  ✗ Docker GPU Runtime 配置失败"
  echo "请检查 NVIDIA 驱动和 Docker 配置。"
  exit 1
fi

echo
echo "== 获取部署代码 =="
DEPLOY_REPO="${DEPLOY_REPO:-https://github.com/your-username/AIModelDeploy.git}"
DEPLOY_DIR="${DEPLOY_DIR:-/opt/AIModelDeploy}"

REQUIRE_CMD git

if [[ -d "${DEPLOY_DIR}/.git" ]]; then
  echo "  ✓ 部署代码已存在: ${DEPLOY_DIR}"
  echo "  更新到最新版本..."
  sudo git -C "${DEPLOY_DIR}" pull || echo "  ⚠ git pull 失败，使用现有代码继续"
else
  echo "  克隆部署仓库: ${DEPLOY_REPO}"
  sudo git clone --depth 1 "${DEPLOY_REPO}" "${DEPLOY_DIR}"
fi

echo
echo "== 同步配置到部署目录 =="
sudo mkdir -p "${AI_ROOT}"
echo "  复制 docker-compose.yml ..."
sudo cp -f "${DEPLOY_DIR}/deploy/docker-compose.yml" "${AI_ROOT}/docker-compose.yml"
echo "  ✓ 配置已同步到 ${AI_ROOT}"

echo
echo "== 检查部署目录 =="
if [[ -d "${AI_ROOT}" ]]; then
  echo "  ✓ 部署目录存在: ${AI_ROOT}"
else
  echo "  ✗ 部署目录不存在: ${AI_ROOT}"
  exit 1
fi

echo
echo "== 检查模型文件 =="
MODEL_DIR="${AI_ROOT}/models/qwen3.6-27b-aggressive-awq"
if [[ -d "${MODEL_DIR}" && -f "${MODEL_DIR}/config.json" ]]; then
  echo "  ✓ 模型文件已存在: ${MODEL_DIR}"
else
  echo "  ⚠ 模型文件不存在，从 ACR 提取..."
  ACR_REGISTRY="${ACR_REGISTRY:-}"
  ACR_NAMESPACE="${ACR_NAMESPACE:-}"
  
  if [[ -z "${ACR_REGISTRY}" || -z "${ACR_NAMESPACE}" ]]; then
    echo "  ✗ 请设置 ACR_REGISTRY 和 ACR_NAMESPACE 环境变量"
    echo "  示例: ACR_REGISTRY=xxx ACR_NAMESPACE=xxx bash scripts/03_cloud_first_boot.sh"
    exit 1
  fi
  
  IMAGE_NAME="${ACR_REGISTRY}/${ACR_NAMESPACE}/model-qwen3.6-27b-aggressive-awq:latest"
  
  echo "  登录 ACR..."
  docker login "${ACR_REGISTRY}"
  
  echo "  拉取模型镜像..."
  docker pull "${IMAGE_NAME}"
  
  echo "  提取模型文件..."
  CONTAINER_NAME="model-extract-$(date +%s)"
  docker create --name "${CONTAINER_NAME}" "${IMAGE_NAME}"
  sudo mkdir -p "${MODEL_DIR}"
  docker cp "${CONTAINER_NAME}:/models/qwen3.6-27b-aggressive-awq/" "${MODEL_DIR}/"
  docker rm "${CONTAINER_NAME}"
  
  echo "  ✓ 模型文件提取完成"
fi

echo
echo "== 启动 AI 语音伴侣服务 =="
echo "进入部署目录..."
cd "${AI_ROOT}"

echo "启动 Docker Compose 服务..."
sudo docker compose up -d

echo
echo "== 服务状态检查 =="
echo "等待容器启动..."
sleep 10

echo "容器状态:"
sudo docker compose ps

echo
echo "== 等待服务就绪 =="
wait_for_service "vLLM" 8000 120
wait_for_service "SillyTavern" 8080 60
wait_for_service "AllTalk API" 7851 60

echo
echo "== 验证服务 =="
echo "检查 vLLM API..."
if curl -sS http://127.0.0.1:8000/v1/models | grep -q "qwen3.6-27b-aggressive-awq"; then
  echo "  ✓ vLLM API 正常"
else
  echo "  ✗ vLLM API 异常"
  echo "查看日志: sudo docker logs vllm_backend"
fi

echo "检查 SillyTavern..."
if curl -sS http://127.0.0.1:8080 | grep -q "SillyTavern"; then
  echo "  ✓ SillyTavern 正常"
else
  echo "  ✗ SillyTavern 异常"
  echo "查看日志: sudo docker logs sillytavern_ui"
fi

echo "检查 AllTalk API..."
if curl -sS http://127.0.0.1:7851/health | grep -q "ok"; then
  echo "  ✓ AllTalk API 正常"
else
  echo "  ✗ AllTalk API 异常"
  echo "查看日志: sudo docker logs alltalk_tts"
fi

echo
echo "========================================"
echo "云端首启配置完成！"
echo "========================================"
echo ""
echo "访问地址:"
echo "  LLM API:       http://公网IP:8000/v1/models"
echo "  SillyTavern:   http://公网IP:8080"
echo "  AllTalk API:   http://公网IP:7851"
echo "  AllTalk 管理页: http://公网IP:7852"
echo ""
echo "配置说明:"
echo "1. 在 SillyTavern 中配置 LLM 后端:"
echo "   - API 类型: OpenAI-compatible"
echo "   - API URL: http://vllm:8000/v1"
echo "   - 模型名: qwen3.6-27b-aggressive-awq"
echo ""
echo "2. 在 SillyTavern 中配置 TTS 后端:"
echo "   - Provider: AllTalk"
echo "   - API URL: http://alltalk:7851"
echo ""
echo "常用命令:"
echo "  查看状态: sudo docker compose ps"
echo "  查看日志: sudo docker compose logs -f"
echo "  停止服务: sudo docker compose down"
echo "  重启服务: sudo docker compose restart"