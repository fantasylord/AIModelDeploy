import os
import sys
from huggingface_hub import snapshot_download

if len(sys.argv) < 3:
    print("Usage: python download_model.py <repo_id> <local_dir>")
    sys.exit(1)

repo_id = sys.argv[1]
local_dir = sys.argv[2]

# Only use mirror if HF_ENDPOINT is not already set (e.g., in CI environments)
if not os.environ.get("HF_ENDPOINT"):
    os.environ["HF_ENDPOINT"] = "https://hf-mirror.com"

print(f"Downloading {repo_id} to {local_dir}...")
print(f"HF_ENDPOINT: {os.environ['HF_ENDPOINT']}")

snapshot_download(
    repo_id=repo_id,
    local_dir=local_dir,
    local_dir_use_symlinks=False
)

print("Download complete!")