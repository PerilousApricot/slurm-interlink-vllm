#!/usr/bin/env bash
# Stop the unprivileged SLURM demo daemons (does NOT touch system munged).
pkill -x slurmctld 2>/dev/null || true
pkill -x slurmd 2>/dev/null || true
sleep 2
pkill -9 -x slurmctld 2>/dev/null || true
pkill -9 -x slurmd 2>/dev/null || true
sleep 1
if pgrep -x slurmctld || pgrep -x slurmd; then
  echo "something still running:"; pgrep -a -x slurmctld; pgrep -a -x slurmd; exit 1
fi
echo "stopped"
