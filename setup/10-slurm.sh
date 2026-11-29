#!/usr/bin/env bash
# Layer 1: unprivileged SLURM (slurmctld + slurmd) on this host.
# Config: slurm.conf + cgroup.conf in the repo root. All the gotchas are
# documented in NOTES.md (foreground -D mode, ABSOLUTE -f paths, munge).
source "$(dirname "$0")/common.sh"

log "L1: unprivileged SLURM"

if ! grep -q "StateSaveLocation=$ROOT/state" "$ROOT/slurm.conf"; then
  warn "slurm.conf paths do not match this repo location — run: make rewire DEST=$ROOT"
fi

# start.sh is idempotent (user-scoped pgrep; slurmctld MUST run -D/foreground
# on this Debian build — see NOTES.md).
"$ROOT/start.sh"

export SLURM_CONF="$ROOT/slurm.conf" SLURM_CONFDIR="$ROOT"
scontrol ping | grep -q "is UP" || die "slurmctld not UP"
sinfo -h | grep -qE "idle|alloc" || die "no node visible in sinfo"
log "L1 ok"
