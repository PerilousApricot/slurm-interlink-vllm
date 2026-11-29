#!/usr/bin/env bash
# Start the unprivileged SLURM demo (layer 1) on this host.
# - munged: uses the system munged (root, systemd) at /var/run/munge
# - slurmctld: MUST run with -D (foreground) — the daemonized mode on this
#   Debian build dies in its slurmscriptd coprocess after ~59s (see NOTES.md)
# - both daemons: MUST be given an ABSOLUTE -f path (relative paths break
#   cgroup.conf lookup in re-exec'd coprocesses/step daemons)
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p logs state spool jobs

# NB: pgrep is scoped to this user — root-owned zombie slurmctld/slurmd
# under /etc/supervisor on this host make a bare `pgrep -x slurmctld` match,
# which would make start.sh wrongly skip starting our daemons.
if pgrep -x -u "$(id -un)" slurmctld >/dev/null; then
  echo "slurmctld already running (pid $(pgrep -x -u "$(id -un)" slurmctld | head -1))"
else
  nohup slurmctld -D -f "$PWD/slurm.conf" >> logs/ctld-stdout.log 2>&1 &
  disown
  echo "slurmctld started (pid $!)"
fi
sleep 2

if pgrep -x -u "$(id -un)" slurmd >/dev/null; then
  echo "slurmd already running (pid $(pgrep -x -u "$(id -un)" slurmd | head -1))"
else
  slurmd -f "$PWD/slurm.conf"
  echo "slurmd started (daemonized)"
fi
sleep 5

export SLURM_CONF="$PWD/slurm.conf"
echo "=== status ==="
scontrol ping
sinfo
