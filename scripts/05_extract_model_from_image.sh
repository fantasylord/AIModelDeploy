#!/usr/bin/env bash
set -Eeuo pipefail

ACR_REGISTRY="${ACR_REGISTRY:-}"
ACR_NAMESPACE="${ACR_NAMESPACE:-}"
MODEL_NAME="${MODEL_NAME:-model-qwen3.6-27b-aggressive-awq}"
MODEL_TAG="${MODEL_TAG:-latest}"
TARGET_DIR="${TARGET_DIR:-/data/ai-server/models/qwen3.6-27b-aggressive-awq}"

echo "========================================"
echo "从 ACR 镜像提取模型文件"
echo "========================================"

echo
echo "== 登录阿里云私有仓库 =="
echo "正在登录: ${ACR_REGISTRY}"
docker login "${ACR_REGISTRY}"

echo
echo "== 拉取模型镜像 =="
IMAGE_NAME="${ACR_REGISTRY}/${ACR_NAMESPACE}/${MODEL_NAME}:${MODEL_TAG}"
echo "拉取镜像: ${IMAGE_NAME}"
docker pull "${IMAGE_NAME}"

echo
echo "== 创建临时容器 =="
CONTAINER_NAME="model-extract-$(date +%s)"
echo "创建容器: ${CONTAINER_NAME}"
docker create --name "${CONTAINER_NAME}" "${IMAGE_NAME}"

echo
echo "== 提取模型文件 =="
echo "目标目录: ${TARGET_DIR}"
sudo mkdir -p "${TARGET_DIR}"
docker cp "${CONTAINER_NAME}:/models/qwen3.6-27b-aggressive-awq/" "${TARGET_DIR}/"
sudo chown -R root:root "${TARGET_DIR}"

echo
echo "== 清理临时容器 =="
docker rm "${CONTAINER_NAME}"

echo
echo "== 验证模型文件 =="
ls -la "${TARGET_DIR}/"

echo
echo "========================================"
echo "模型文件提取完成！"
echo "========================================"
echo ""
echo "常用命令:"
echo "  启动服务: cd /data/ai-server && docker compose up -d"