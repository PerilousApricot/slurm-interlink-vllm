#!/usr/bin/env bash
# Preflight for the interLink sidecar on the submit host (gw30) — run as mltfpilot BEFORE
# enabling the service. The shared FS is the CephFS home: /mnt/ceph/home/mltfpilot.
set -uo pipefail
fail=0
ok()  { echo "  OK   $*"; }
bad() { echo "  FAIL $*"; fail=1; }

ROOT=/mnt/ceph/home/mltfpilot/.interlink/jobs

echo "== paths/binaries on ssam01 =="
for b in sbatch scancel squeue sinfo apptainer; do
  command -v $b >/dev/null && ok "$b -> $(command -v $b)" || bad "$b not on PATH (fix SlurmConfig.yaml paths)"
done

echo "== SLURM auth as $(whoami) =="
scontrol ping >/dev/null 2>&1 && ok "$(scontrol ping)" || bad "scontrol ping — munge/SLURM_CONF broken for this account"
squeue -u "$(whoami)" >/dev/null 2>&1 && ok "squeue works" || bad "squeue denied"

echo "== shared FS on ssam01 =="
mkdir -p "$ROOT" && touch "$ROOT/.rw" && rm -f "$ROOT/.rw" \
  && ok "$ROOT writable" || bad "$ROOT not writable"

echo "== shared FS + apptainer on a compute node (the checks that bite later) =="
# sbatch a real job that proves the mount is present+writeable WHERE THE JOB
# RUNS, and that a container runtime exists there. Answer lands on CephFS.
if OUT=$(mktemp "$ROOT/.preflight.XXXXXX" 2>/dev/null); then
job=$(sbatch --parsable --output="$OUT" \
  --wrap='hostname; if test -w '"$ROOT"'; then echo MOUNT-OK; fi; if command -v apptainer >/dev/null 2>&1 || command -v singularity >/dev/null 2>&1; then echo APPTAINER-OK; else echo APPTAINER-MISSING; fi' 2>&1)
if [ -n "$job" ] && [ "${job//[^0-9]/}" = "$job" ]; then
  scontrol wait_jobid="$job" MaxWait=120 >/dev/null 2>&1 || true
  # Ask the CONTROLLER who ran it and what happened — the output file can be
  # empty precisely because the node's ceph is broken, so it can't be the only source.
  JOBINFO=$(scontrol show job "$job" 2>/dev/null | tr ' ' '\n')
  NODE=$(echo "$JOBINFO" | sed -n 's/^NodeList=//p' | head -1)
  STATE=$(echo "$JOBINFO" | sed -n 's/^JobState=\([A-Z_]*\).*/\1/p' | head -1)
  [ -n "$NODE" ] && [ "$NODE" != "None assigned" ] || NODE="(never assigned a node)"
  echo "  job $job: state=$STATE node=$NODE"
  if [ "$STATE" = "PENDING" ]; then
    bad "job $job still PENDING after 120s on $NODE — mount/runtime checks not performed; reason: $(echo "$JOBINFO" | sed -n 's/^Reason=//p' | head -1)"
  else
    if grep -q MOUNT-OK "$OUT" 2>/dev/null; then
      ok "compute node $NODE sees+writes $ROOT"
    elif [ -s "$OUT" ]; then
      bad "compute node $NODE ran the probe but $ROOT is NOT mounted/writable there (output proves the node could write its OWN path — see below)"
    else
      bad "compute node $NODE produced NO output file at $ROOT/.preflight.* — if it could not write there, that IS the ceph failure (or slurmd writes spool instead)"
    fi
    if grep -q APPTAINER-OK "$OUT" 2>/dev/null; then
      ok "compute node $NODE has apptainer/singularity on PATH"
    elif grep -q APPTAINER-MISSING "$OUT" 2>/dev/null; then
      bad "compute node $NODE has NO apptainer/singularity on PATH (may be behind 'module load' — check 'module avail apptainer') — jobs will exit 127"
    else
      bad "apptainer check inconclusive on $NODE (probe output missing)"
    fi
    echo "  ---- probe output from $NODE ----"; sed 's/^/  | /' "$OUT" 2>/dev/null || echo "  | <file empty or unreadable>"
    echo "  --------------------------------"
  fi
  squeue -j "$job" -h 2>/dev/null | grep -q . && scancel "$job" 2>/dev/null
else
  bad "could not submit test job: $job"
fi
rm -f "$OUT"
else
  bad "cannot create temp file in $ROOT — skipping compute-node check"
fi

echo
[ $fail -eq 0 ] && echo "PREFLIGHT PASS" || echo "PREFLIGHT FAIL — fix above before step 3 of the README"
exit $fail
