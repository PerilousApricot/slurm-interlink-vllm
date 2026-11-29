#!/usr/bin/env bash
# Layer 4: vLLM-CPU — SIF from the official image, demo model, and the pod
# scheduled onto the interLink virtual node (pod -> SLURM job -> apptainer
# -> vllm serve, port 8000 exposed via wstunnel).
source "$(dirname "$0")/common.sh"

log "L4: vLLM-CPU on the SLURM virtual node"

"$ROOT/vllm/get-sif.sh"
"$ROOT/vllm/get-model.sh"

# NB: the pod manifest carries --time=02:00:00 (SLURM time limit) — the job
# self-drains after 2h; just re-apply to resubmit.
k delete pod vllm-cpu -n default --ignore-not-found
k apply -f "$ROOT/vllm/vllm-pod.yaml"

log "pod submitted — waiting for the SLURM job + vLLM (model load ~90s)..."
wait_for 120 "pod Running" \
  bash -c "kubectl -n default get pod vllm-cpu -o jsonpath='{.status.phase}' 2>/dev/null | grep -q Running"
wait_for 300 "pod ready" \
  bash -c "kubectl -n default get pod vllm-cpu -o jsonpath='{.status.containerStatuses[0].ready}' 2>/dev/null | grep -q true"
wait_for 300 "shadow service has endpoints" \
  bash -c "kubectl -n default-shadow get endpoints vllm-cpu-default -o jsonpath='{.subsets[0].addresses[0].ip}' 2>/dev/null | grep -qE '[0-9]+'"
log "L4 ok"
