#!/usr/bin/env bash
# Ensure the vLLM-CPU SIF exists. Built from the OFFICIAL docker image
# (user directive: never build vLLM from source here).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SIF="$ROOT/vllm/vllm-cpu.sif"
IMAGE="${VLLM_IMAGE:-vllm/vllm-openai-cpu:v0.34.0-x86_64}"
APPTAINER="${APPTAINER:-$HOME/opt/apptainer/usr/bin/apptainer}"

if [ -f "$SIF" ]; then echo "SIF present: $SIF"; exit 0; fi
[ -x "$APPTAINER" ] || { echo "apptainer not found at $APPTAINER" >&2; exit 1; }

# /tmp is a small tmpfs on some hosts — the squashfs build OOMs there.
export TMPDIR="${TMPDIR:-$ROOT/.tmp}"
mkdir -p "$TMPDIR"

if docker info >/dev/null 2>&1; then d() { docker "$@"; }; else d() { sg docker -c "docker $*"; }; fi

echo "pulling $IMAGE ..."
d pull "$IMAGE"
TGZ="$ROOT/vllm/vllm-openai-cpu.tgz"
echo "saving image -> $TGZ"
d save "$IMAGE" -o "$TGZ"
echo "building SIF (squashfs stage is CPU-bound, a few minutes)..."
"$APPTAINER" build --force "$SIF" "docker-archive:$TGZ"
rm -f "$TGZ"
echo "SIF built: $SIF"
