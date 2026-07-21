#!/usr/bin/env bash
set -Eeuo pipefail

ACR_REGISTRY="${ACR_REGISTRY:-}"
ACR_NAMESPACE="${ACR_NAMESPACE:-}"

echo "========================================"
echo "从阿里云私有仓库拉取镜像并改tag"
echo "========================================"

echo
echo "== 登录阿里云私有仓库 =="
echo "正在登录: ${ACR_REGISTRY}"
docker login "${ACR_REGISTRY}"

echo
echo "== 拉取镜像并改tag =="

IMAGES=(
  "cuda:12.4.1-base-ubuntu22.04|nvidia/cuda:12.4.1-base-ubuntu22.04"
  "vllm-openai:latest|vllm/vllm-openai:latest"
  "sillytavern:latest|ghcr.io/sillytavern/sillytavern:latest"
  "alltalk_tts:latest-xtts|erew123/alltalk_tts:latest-xtts"
)

for item in "${IMAGES[@]}"; do
  ACR_TAG="${item%%|*}"
  TARGET_TAG="${item##*|}"
  
  echo ""
  echo "处理: ${TARGET_TAG}"
  echo "  从 ACR 拉取..."
  docker pull "${ACR_REGISTRY}/${ACR_NAMESPACE}/${ACR_TAG}"
  
  echo "  改 tag..."
  docker tag "${ACR_REGISTRY}/${ACR_NAMESPACE}/${ACR_TAG}" "${TARGET_TAG}"
  
  echo "  ✓ 完成"
done

echo
echo "== 验证镜像 =="
docker images

echo
echo "========================================"
echo "镜像拉取完成！"
echo "========================================"
echo ""
echo "常用命令:"
echo "  查看镜像: docker images"
echo "  删除私仓tag: docker rmi ${ACR_REGISTRY}/${ACR_NAMESPACE}/<image>:<tag>"
echo "  启动服务: cd /data/ai-server && docker compose up -d"