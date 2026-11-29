# Shared helpers for the setup scripts. Sourced by every setup/*.sh.
set -euo pipefail

# Repo root = parent of the setup/ dir these scripts live in.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export SLURM_DEMO_HOME="$ROOT"
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/agent-router.yaml}"
export KIND_CLUSTER="${KIND_CLUSTER:-agent-router}"
export PATH="$HOME/bin:$PATH"

KIND_BIN="$(command -v kind || echo "$HOME/bin/kind")"
HELM_BIN="$(command -v helm || echo "$HOME/bin/helm")"

log()  { echo -e "\n\033[1;36m[setup]\033[0m $*"; }
die()  { echo -e "\033[1;31m[setup] FATAL: $*\033[0m" >&2; exit 1; }
warn() { echo -e "\033[1;33m[setup] WARN: $*\033[0m" >&2; }

# kubectl against the demo cluster
k() { kubectl "$@"; }

# docker — hermes may need the docker group (kind era) or may have direct access.
if docker info >/dev/null 2>&1; then
  d() { docker "$@"; }
else
  d() { sg docker -c "docker $*"; }
fi

# wait_for <timeout-seconds> <description> <cmd...>
wait_for() {
  local t="$1" desc="$2"; shift 2
  local end=$((SECONDS + t))
  until "$@" >/dev/null 2>&1; do
    if [ "$SECONDS" -ge "$end" ]; then die "timeout (${t}s): $desc"; fi
    sleep 5
  done
  echo "  ok: $desc"
}
