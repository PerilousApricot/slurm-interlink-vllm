#!/usr/bin/env bash
# enable-gw30.sh — one-shot interLink sidecar enablement on the submit host.
# Run AS mltfpilot on gw30.vm.accre.dev. Idempotent: safe to re-run.
#
#   curl -fsSL https://raw.githubusercontent.com/PerilousApricot/slurm-interlink-vllm/main/interlink-prod/enable-gw30.sh -o enable-gw30.sh
#   less enable-gw30.sh && bash enable-gw30.sh
set -euo pipefail

REPO_TARBALL=https://codeload.github.com/PerilousApricot/slurm-interlink-vllm/tar.gz/refs/heads/main
REQ_USER=mltfpilot
PORT=4001

die() { echo; echo "ENABLE-FAILED: $*" >&2; exit 1; }

[ "$(whoami)" = "$REQ_USER" ] \
  || die "run as $REQ_USER (DataRootFolder + units live in its home), not $(whoami)"

echo "== 0. environment =="
command -v sbatch >/dev/null || die "slurm client not installed on this host"
scontrol ping >/dev/null 2>&1 || die "scontrol ping failed — slurm.conf/munge broken for $REQ_USER"
echo "  slurm OK: $(scontrol ping 2>&1 | head -1)"

# A user manager can be ALIVE but invisible to a sudo -iu / su shell, which
# never gets XDG_RUNTIME_DIR or the session bus address from logind. Probe
# before condemning the account to the system variant.
if ! systemctl --user daemon-reload >/dev/null 2>&1; then
  RUNTIME="/run/user/$(id -u)"
  if [ -S "$RUNTIME/bus" ]; then
    echo "  user manager is alive; importing session env and retrying"
    export XDG_RUNTIME_DIR="$RUNTIME"
    export DBUS_SESSION_BUS_ADDRESS="unix:path=$RUNTIME/bus"
  fi
fi
systemctl --user daemon-reload >/dev/null 2>&1 \
  || die "no usable systemd user manager (and no live \$RUNTIME/bus) — run instead: curl -fsSL https://raw.githubusercontent.com/PerilousApricot/slurm-interlink-vllm/main/interlink-prod/enable-gw30-system.sh -o enable-gw30-system.sh && bash enable-gw30-system.sh"
echo "  systemd --user OK"
if ss -tln 2>/dev/null | grep -q ":$PORT " && ! systemctl --user is-active -q interlink-sidecar 2>/dev/null; then
  die "port $PORT is held by something that is not interlink-sidecar — resolve before proceeding"
fi

echo "== 1. fetch package =="
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
curl -fsSL "$REPO_TARBALL" | tar xz -C "$WORK" --strip-components=1
PKG="$WORK/interlink-prod"; [ -d "$PKG" ] || die "package not found in tarball"

echo "== 2. preflight (slurm auth, CephFS + apptainer on a compute node) =="
"$PKG/ssam01/preflight-check.sh" || die "preflight failed — fix what it flagged, then re-run"

echo "== 3. linger (persists the user unit across logout/reboot) =="
loginctl enable-linger "$REQ_USER" 2>/dev/null \
  || echo "  WARN: could not enable linger (needs root on many sites): loginctl enable-linger $REQ_USER"

echo "== 4. sidecar install + start =="
( cd "$PKG/ssam01-user" && ./install.sh )

echo
echo "== ENABLED =="
systemctl --user status interlink-sidecar --no-pager -l | head -5
echo "  config: ~/.config/interlink/SlurmConfig.yaml   logs: journalctl --user -u interlink-sidecar -f"
echo
echo "STILL MANUAL (root / other machines):"
echo "  [ ] firewall $PORT to the k8s node CIDR ONLY (the sidecar API is unauthenticated)"
echo "  [ ] k8s: argocd app sync interlink  (pluginEndpoint -> gw30) ; if values changed:"
echo "        kubectl -n interlink rollout restart deploy interlink-slurm-node-node && approve fresh CSR"
echo "  [ ] smoke: README step 6 busybox pod (also needs *.k8s.vampire only for exposed-port pods)"
