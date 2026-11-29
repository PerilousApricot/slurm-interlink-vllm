#!/bin/bash
# Start the interLink SLURM plugin (edge) as user hermes.
# Talks to local unprivileged SLURM (env.sh) and serves the in-cluster
# interLink API at 172.18.0.1:4000 (kind host-bridge address).
set -e
cd /home/hermes/slurm-demo
source env.sh
export SLURMCONFIGPATH=/home/hermes/slurm-demo/interlink/SlurmConfig.yaml
# Plugin runs directly on the host fs: materialize exported configmap/secret/
# projected-volume files into the job dir immediately (not via env at job run).
export SHARED_FS=true
if ss -tln 2>/dev/null | grep -q ':4000 '; then
  echo "interlink-plugin already listening on :4000"
  exit 0
fi
nohup ./interlink-plugin >> /home/hermes/slurm-demo/interlink/plugin.log 2>&1 &
disown
sleep 3
if ss -tln 2>/dev/null | grep -q ':4000 '; then
  echo "interlink-plugin listening on :4000, log: interlink/plugin.log"
else
  echo "FAILED to start (not listening) — see interlink/plugin.log" >&2
  exit 1
fi
