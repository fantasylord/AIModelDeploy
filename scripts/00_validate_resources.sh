#!/usr/bin/env bash
set -Eeuo pipefail

echo "== 资源地址校验：只检查地址/元数据，不下载模型或镜像层 =="

REQUIRED_TOOLS=("curl" "wc" "tr" "awk")
for tool in "${REQUIRED_TOOLS[@]}"; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "错误：缺少命令 $tool，请先安装。"
    exit 1
  fi
done

HEAD_TIMEOUT="${HEAD_TIMEOUT:-15}"
MAX_RETRIES="${MAX_RETRIES:-2}"

retry_head() {
  local label="$1"
  local url="$2"
  local attempt=1
  local status=0
  local length=0
  local type=""

  while [ "$attempt" -le "$MAX_RETRIES" ]; do
    if [ "$attempt" -gt 1 ]; then
      echo "  重试 ($attempt/$MAX_RETRIES)..."
    fi
    status="$(curl -L -sS -o /dev/null -w '%{http_code}' -I --max-time "$HEAD_TIMEOUT" "$url" 2>/dev/null)"
    if [ "$status" -ge 200 ] && [ "$status" -lt 400 ]; then
      length="$(curl -L -sS -o /dev/null -w '%{size_download}' -I --max-time "$HEAD_TIMEOUT" "$url" 2>/dev/null)"
      type="$(curl -L -sS -o /dev/null -w '%{content_type}' -I --max-time "$HEAD_TIMEOUT" "$url" 2>/dev/null)"
      printf '%-50s HTTP=%s SIZE=%s TYPE=%s\n' "$label" "$status" "$length" "$type"
      return 0
    fi
    attempt=$((attempt + 1))
    sleep 2
  done
  printf '%-50s HTTP=%s FAIL\n' "$label" "$status"
  return 1
}

retry_json() {
  local label="$1"
  local url="$2"
  local attempt=1
  local status=0
  local bytes=0

  while [ "$attempt" -le "$MAX_RETRIES" ]; do
    if [ "$attempt" -gt 1 ]; then
      echo "  重试 ($attempt/$MAX_RETRIES)..."
    fi
    status="$(curl -L -sS -o /tmp/resource-check.json -w '%{http_code}' --max-time "$HEAD_TIMEOUT" "$url" 2>/dev/null)"
    if [ "$status" -ge 200 ] && [ "$status" -lt 400 ]; then
      bytes="$(wc -c </tmp/resource-check.json | tr -d ' ')"
      printf '%-50s HTTP=%s JSON_SIZE=%s\n' "$label" "$status" "$bytes"
      rm -f /tmp/resource-check.json
      return 0
    fi
    attempt=$((attempt + 1))
    sleep 2
  done
  printf '%-50s HTTP=%s FAIL\n' "$label" "$status"
  rm -f /tmp/resource-check.json
  return 1
}

echo
echo "--- 基础工具与脚本 ---"
retry_head "Docker install script" "https://get.docker.com"
retry_head "NVIDIA toolkit GPG key" "https://nvidia.github.io/libnvidia-container/gpgkey"
retry_head "NVIDIA toolkit apt list" "https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list"

echo
echo "--- 模型仓库页面 ---"
retry_head "Qwen3.6-27B-Aggressive-AWQ model page" "https://huggingface.co/philbert440/Qwen3.6-27B-Uncensored-Aggressive-W4A16-AWQ"
retry_head "XTTS-v2 model page" "https://huggingface.co/coqui/XTTS-v2"

echo
echo "--- 容器镜像页面 ---"
retry_head "vLLM Docker Hub page" "https://hub.docker.com/r/vllm/vllm-openai"
retry_head "SillyTavern GHCR page" "https://github.com/SillyTavern/SillyTavern/pkgs/container/sillytavern"
retry_head "AllTalk V2 GitHub branch" "https://github.com/erew123/alltalk_tts/tree/alltalkbeta"

echo
echo "--- HuggingFace 模型元数据 API ---"
retry_json "Qwen3.6-27B-Aggressive-AWQ API" "https://huggingface.co/api/models/philbert440/Qwen3.6-27B-Uncensored-Aggressive-W4A16-AWQ"
retry_json "XTTS-v2 model API" "https://huggingface.co/api/models/coqui/XTTS-v2"

echo
echo "--- Docker Hub 镜像标签 API ---"
retry_json "vLLM latest tag" "https://registry.hub.docker.com/v2/repositories/vllm/vllm-openai/tags/latest"
retry_json "AllTalk latest-xtts tag" "https://registry.hub.docker.com/v2/repositories/erew123/alltalk_tts/tags/latest-xtts"

echo
echo "--- Qwen3.6-27B-Aggressive-AWQ 模型关键文件 ---"
QWEN_FILES=(
  "model.safetensors.index.json"
  "tokenizer.json"
  "config.json"
)
for file in "${QWEN_FILES[@]}"; do
  retry_head "Qwen3.6-27B/$file" "https://huggingface.co/philbert440/Qwen3.6-27B-Uncensored-Aggressive-W4A16-AWQ/resolve/main/$file"
done

echo
echo "--- XTTS-v2 模型文件 ---"
XTTS_FILES=(
  "model.pth"
  "dvae.pth"
  "mel_stats.pth"
  "speakers_xtts.pth"
  "config.json"
  "vocab.json"
)
for file in "${XTTS_FILES[@]}"; do
  retry_head "XTTS-v2/$file" "https://huggingface.co/coqui/XTTS-v2/resolve/main/$file"
done

echo
echo "--- GitHub API 校验 ---"
retry_json "SillyTavern releases API" "https://api.github.com/repos/SillyTavern/SillyTavern/releases/latest"
retry_json "AllTalk releases API" "https://api.github.com/repos/erew123/alltalk_tts/releases/latest"

echo
echo "== 校验完成 =="
echo "注意：以上检查只验证地址可访问性，不下载大文件。"
echo "若某些地址返回 HTTP 401/403，可能是需要认证的 API，属正常现象。"