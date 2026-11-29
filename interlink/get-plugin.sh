#!/usr/bin/env bash
# Fetch (or verify) the interLink SLURM plugin binary.
# Source: github.com/interlink-hq/interlink-slurm-plugin (its own releases,
# NOT the main interlink repo which ships no plugin assets).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/interlink-plugin"
VER="${PLUGIN_VERSION:-0.6.3}"
ASSET="interlink-sidecar-slurm_Linux_x86_64"
URL="https://github.com/interlink-hq/interlink-slurm-plugin/releases/download/$VER/$ASSET"

if [ "$VER" = "0.6.3" ]; then
  EXPECTED="11de603dea8271f672a077915f45d82f1df7721e9193c923290445bcc7476041"
else
  EXPECTED=$(curl -fsSL "https://github.com/interlink-hq/interlink-slurm-plugin/releases/download/$VER/checksums.txt" \
    | awk -v a="$ASSET" '$2==a {print $1}')
  [ -n "$EXPECTED" ] || { echo "no checksum for $ASSET in $VER" >&2; exit 1; }
fi

if [ -f "$BIN" ] && [ "$(sha256sum "$BIN" | cut -d' ' -f1)" = "$EXPECTED" ]; then
  echo "interlink-plugin present (sha256 ok)"
  exit 0
fi

echo "downloading interlink-sidecar-slurm $VER (linux-amd64)..."
curl -L -f -o "$BIN.tmp" "$URL"
echo "$EXPECTED  $BIN.tmp" | sha256sum -c - || { rm -f "$BIN.tmp"; echo "checksum mismatch" >&2; exit 1; }
mv "$BIN.tmp" "$BIN" && chmod +x "$BIN"
echo "interlink-plugin installed: $BIN"
