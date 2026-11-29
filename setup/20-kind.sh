#!/usr/bin/env bash
# Layer 2: kind cluster (API pinned to 127.0.0.1:16443 — the host k3s
# owns :6443 and the sandbox shares the host netns).
source "$(dirname "$0")/common.sh"

log "L2: kind cluster '$KIND_CLUSTER'"

if "$KIND_BIN" get clusters 2>/dev/null | grep -qx "$KIND_CLUSTER"; then
  log "cluster exists — verifying node"
else
  "$KIND_BIN" create cluster --name "$KIND_CLUSTER" \
    --config "$ROOT/kind/kind-agent-router.yaml" --wait 300s
fi

"$KIND_BIN" get kubeconfig --name "$KIND_CLUSTER" > "$KUBECONFIG"
# NB: kubectl >= ~1.37 requires --all (or explicit names) for resource-type waits
wait_for 240 "kind node Ready" k wait --for=condition=Ready --all --timeout=4m nodes
log "L2 ok (kubeconfig: $KUBECONFIG)"
