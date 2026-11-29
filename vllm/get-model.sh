#!/usr/bin/env bash
# Ensure the demo model is present in vllm/model/.
#
# The committed files (config.json, tokenizers, ...) describe a ~130M
# SmolLM2-derivative DPO checkpoint — an HF-internal experiment
# ("smollm2-135M-8k-lc100k-dpo-ultaf", see vllm/model/README.md +
# trainer_state). The 269MB weights are NOT committed. Priority:
#   1. weights already present  -> done
#   2. HF_MODEL_REPO=<repo>     -> download that HF repo into vllm/model/
#   3. otherwise                -> generate random weights from the
#      committed config.json (outputs are gibberish, but the whole stack —
#      routing, tunnel, failover — behaves identically)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
M="$ROOT/vllm/model"

if [ -f "$M/model.safetensors" ]; then echo "model present: $M"; exit 0; fi

if [ -n "${HF_MODEL_REPO:-}" ]; then
  echo "downloading HF_MODEL_REPO=$HF_MODEL_REPO -> $M ..."
  if command -v hf >/dev/null 2>&1; then
    hf download "$HF_MODEL_REPO" --local-dir "$M"
  elif command -v huggingface-cli >/dev/null 2>&1; then
    huggingface-cli download "$HF_MODEL_REPO" --local-dir "$M"
  else
    git clone "https://huggingface.co/$HF_MODEL_REPO" "$M"
    rm -rf "$M/.git"
  fi
  exit 0
fi

echo "no weights and no HF_MODEL_REPO set — generating random weights (needs torch+transformers+safetensors)..."
python3 "$ROOT/vllm/generate-weights.py" "$M"
