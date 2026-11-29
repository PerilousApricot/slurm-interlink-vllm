#!/usr/bin/env bash
# Teardown the whole stack: in-cluster releases, kind cluster, host plugin,
# SLURM daemons. SLURM state/ dirs are kept (harmless; start.sh reuses them).
source "$(dirname "$0")/common.sh"

log "teardown"

if [ -f "$KUBECONFIG" ] && k get nodes >/dev/null 2>&1; then
  k delete pod vllm-cpu -n default --ignore-not-found 2>/dev/null || true
  "$HELM_BIN" uninstall -n envoy-ai-gateway-system aieg        --ignore-not-found 2>/dev/null || true
  "$HELM_BIN" uninstall -n envoy-ai-gateway-system aieg-crd    --ignore-not-found 2>/dev/null || true
  "$HELM_BIN" uninstall -n envoy-gateway-system      eg        --ignore-not-found 2>/dev/null || true
  "$HELM_BIN" uninstall -n ingress-nginx             ingress-nginx --ignore-not-found 2>/dev/null || true
  "$HELM_BIN" uninstall -n interlink                 virtual-node --ignore-not-found 2>/dev/null || true
  "$KIND_BIN" delete cluster --name "$KIND_CLUSTER" 2>/dev/null || true
  rm -f "$KUBECONFIG"
else
  echo "  no live cluster at $KUBECONFIG — skipping in-cluster teardown"
fi

"$ROOT/interlink/stop-plugin.sh" >/dev/null 2>&1 || true
"$ROOT/stop.sh" || true
log "teardown done"
