#!/usr/bin/env bash
# Layer 0: host prerequisites (unprivileged demo on this host).
source "$(dirname "$0")/common.sh"

log "L0: host prerequisites"
fail=0
check() { if [ "$1" = "0" ]; then echo "  ok: $2"; else echo "  MISSING: $2"; fail=1; fi; }

command -v slurmctld >/dev/null;  check $? "slurmctld (Debian slurm-wlm)"
command -v slurmd    >/dev/null;  check $? "slurmd"
command -v sbatch    >/dev/null;  check $? "sbatch (slurm-client)"
[ -S /var/run/munge/munge.socket.2 ]; check $? "system munged socket (/var/run/munge)"
command -v docker    >/dev/null;  check $? "docker"
[ -x "$KIND_BIN" ];                  check $? "kind ($KIND_BIN)"
[ -x "$HELM_BIN" ];                  check $? "helm ($HELM_BIN)"
command -v kubectl   >/dev/null;  check $? "kubectl"
command -v curl      >/dev/null;  check $? "curl"
command -v python3   >/dev/null;  check $? "python3"
[ -x "$HOME/opt/apptainer/usr/bin/apptainer" ]; check $? "unprivileged apptainer (~$HOME/opt/apptainer — see README)"

# 6817 may already be held by the running demo — that's fine, only warn.
if ss -tln | grep -q ':6817 '; then warn "port 6817 busy (SLURM already running? — L1 will verify)"; fi
if ss -tln | grep -q ':4000 '; then
  if pgrep -x -u "$(id -un)" interlink-plugi >/dev/null 2>&1; then
    echo "  ok: plugin already on :4000"
  else warn "port 4000 busy and not our plugin — fix before L3"; fi
fi

[ "$fail" = "0" ] || die "prerequisites missing (see above)"
log "L0 ok"
