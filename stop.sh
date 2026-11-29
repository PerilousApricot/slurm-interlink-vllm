#!/usr/bin/env bash
# Stop the unprivileged SLURM demo daemons (does NOT touch system munged).
# NB: checks are user-scoped — this host has root-owned zombie
# slurmctld/slurmd under /etc/supervisor that we can't (and needn't) kill.
pkill -x -u "$(id -un)" slurmctld 2>/dev/null || true
pkill -x -u "$(id -un)" slurmd 2>/dev/null || true
sleep 2
pkill -9 -x -u "$(id -un)" slurmctld 2>/dev/null || true
pkill -9 -x -u "$(id -un)" slurmd 2>/dev/null || true
sleep 1
if pgrep -x -u "$(id -un)" slurmctld || pgrep -x -u "$(id -un)" slurmd; then
  echo "something still running:"; pgrep -a -x -u "$(id -un)" slurmctld; pgrep -a -x -u "$(id -un)" slurmd; exit 1
fi
echo "stopped"
