<#
.SYNOPSIS
资源地址校验脚本 - 只检查地址/元数据，不下载模型或镜像层

.DESCRIPTION
本脚本用于在部署前校验所有必要资源的可访问性，包括模型文件、容器镜像、安装脚本等。
适用于 Windows 宿主机环境，使用 PowerShell 原生命令。

.PARAMETER Timeout
HTTP 请求超时时间（秒），默认 15

.PARAMETER MaxRetries
最大重试次数，默认 2

.EXAMPLE
.\00_validate_resources.ps1

.EXAMPLE
.\00_validate_resources.ps1 -Timeout 30 -MaxRetries 3

.NOTES
校验时间：2026-07-20
#>

param(
    [int]$Timeout = 15,
    [int]$MaxRetries = 2
)

$ErrorActionPreference = "Continue"

function Test-Url {
    param(
        [string]$Label,
        [string]$Url
    )
    
    $attempt = 1
    $success = $false
    $statusCode = 0
    $contentLength = 0
    $contentType = ""
    
    while ($attempt -le $MaxRetries) {
        if ($attempt -gt 1) {
            Write-Host "  重试 ($attempt/$MaxRetries)..."
        }
        
        try {
            $response = Invoke-WebRequest -Uri $Url -Method Head -UseBasicParsing -TimeoutSec $Timeout
            $statusCode = $response.StatusCode
            $contentType = $response.ContentType
            if ($response.Headers.ContainsKey("Content-Length")) {
                $contentLength = $response.Headers["Content-Length"]
            }
            
            if ($statusCode -ge 200 -and $statusCode -lt 400) {
                $success = $true
                break
            }
        }
        catch {
            $statusCode = $_.Exception.Response.StatusCode.value__
            if (-not $statusCode) {
                $statusCode = 0
            }
        }
        
        $attempt++
        Start-Sleep -Seconds 2
    }
    
    if ($success) {
        Write-Host ("{0,-50} HTTP={1} SIZE={2} TYPE={3}" -f $Label, $statusCode, $contentLength, $contentType) -ForegroundColor Green
    } else {
        Write-Host ("{0,-50} HTTP={1} FAIL" -f $Label, $statusCode) -ForegroundColor Red
    }
    
    return $success
}

function Test-JsonApi {
    param(
        [string]$Label,
        [string]$Url
    )
    
    $attempt = 1
    $success = $false
    $statusCode = 0
    $jsonSize = 0
    
    while ($attempt -le $MaxRetries) {
        if ($attempt -gt 1) {
            Write-Host "  重试 ($attempt/$MaxRetries)..."
        }
        
        try {
            $response = Invoke-WebRequest -Uri $Url -Method Get -UseBasicParsing -TimeoutSec $Timeout
            $statusCode = $response.StatusCode
            $jsonSize = $response.Content.Length
            
            if ($statusCode -ge 200 -and $statusCode -lt 400) {
                $success = $true
                break
            }
        }
        catch {
            $statusCode = $_.Exception.Response.StatusCode.value__
            if (-not $statusCode) {
                $statusCode = 0
            }
        }
        
        $attempt++
        Start-Sleep -Seconds 2
    }
    
    if ($success) {
        Write-Host ("{0,-50} HTTP={1} JSON_SIZE={2}" -f $Label, $statusCode, $jsonSize) -ForegroundColor Green
    } else {
        Write-Host ("{0,-50} HTTP={1} FAIL" -f $Label, $statusCode) -ForegroundColor Red
    }
    
    return $success
}

Write-Host "== 资源地址校验：只检查地址/元数据，不下载模型或镜像层 ==" -ForegroundColor Cyan
Write-Host ""

Write-Host "--- 基础工具与脚本 ---" -ForegroundColor Yellow
Test-Url "Docker install script" "https://get.docker.com"
Test-Url "NVIDIA toolkit GPG key" "https://nvidia.github.io/libnvidia-container/gpgkey"
Test-Url "NVIDIA toolkit apt list" "https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list"

Write-Host ""
Write-Host "--- 模型仓库页面 ---" -ForegroundColor Yellow
Test-Url "Qwen3.6-27B-Aggressive-AWQ model page" "https://huggingface.co/philbert440/Qwen3.6-27B-Uncensored-Aggressive-W4A16-AWQ"
Test-Url "XTTS-v2 model page" "https://huggingface.co/coqui/XTTS-v2"

Write-Host ""
Write-Host "--- 容器镜像页面 ---" -ForegroundColor Yellow
Test-Url "vLLM Docker Hub page" "https://hub.docker.com/r/vllm/vllm-openai"
Test-Url "SillyTavern GHCR page" "https://github.com/SillyTavern/SillyTavern/pkgs/container/sillytavern"
Test-Url "AllTalk V2 GitHub branch" "https://github.com/erew123/alltalk_tts/tree/alltalkbeta"

Write-Host ""
Write-Host "--- HuggingFace 模型元数据 API ---" -ForegroundColor Yellow
Test-JsonApi "Qwen3.6-27B-Aggressive-AWQ API" "https://huggingface.co/api/models/philbert440/Qwen3.6-27B-Uncensored-Aggressive-W4A16-AWQ"
Test-JsonApi "XTTS-v2 model API" "https://huggingface.co/api/models/coqui/XTTS-v2"

Write-Host ""
Write-Host "--- Docker Hub 镜像标签 API ---" -ForegroundColor Yellow
Test-JsonApi "vLLM latest tag" "https://registry.hub.docker.com/v2/repositories/vllm/vllm-openai/tags/latest"
Test-JsonApi "AllTalk latest-xtts tag" "https://registry.hub.docker.com/v2/repositories/erew123/alltalk_tts/tags/latest-xtts"

Write-Host ""
Write-Host "--- Qwen3.6-27B-Aggressive-AWQ 模型关键文件 ---" -ForegroundColor Yellow
$qwenFiles = @(
    "model.safetensors.index.json",
    "tokenizer.json",
    "config.json"
)
foreach ($file in $qwenFiles) {
    Test-Url "Qwen3.6-27B/$file" "https://huggingface.co/philbert440/Qwen3.6-27B-Uncensored-Aggressive-W4A16-AWQ/resolve/main/$file"
}

Write-Host ""
Write-Host "--- XTTS-v2 模型文件 ---" -ForegroundColor Yellow
$xttsFiles = @(
    "model.pth",
    "dvae.pth",
    "mel_stats.pth",
    "speakers_xtts.pth",
    "config.json",
    "vocab.json"
)
foreach ($file in $xttsFiles) {
    Test-Url "XTTS-v2/$file" "https://huggingface.co/coqui/XTTS-v2/resolve/main/$file"
}

Write-Host ""
Write-Host "--- GitHub API 校验 ---" -ForegroundColor Yellow
Test-JsonApi "SillyTavern releases API" "https://api.github.com/repos/SillyTavern/SillyTavern/releases/latest"
Test-JsonApi "AllTalk releases API" "https://api.github.com/repos/erew123/alltalk_tts/releases/latest"

Write-Host ""
Write-Host "== 校验完成 ==" -ForegroundColor Cyan
Write-Host "注意：以上检查只验证地址可访问性，不下载大文件。"
Write-Host "若某些地址返回 HTTP 401/403，可能是需要认证的 API，属正常现象。"