#!/usr/bin/env bash
# Layer 5: Agent Router = Envoy Gateway 1.10 + AI Gateway 1.3.0.
# Charts are on docker.io (the ghcr theagentrouter path 403s). The EG
# install carries the aieg xDS-translation hooks (agent-router/aieg-eg-values.yaml).
source "$(dirname "$0")/common.sh"

log "L5: Envoy Gateway + AI Gateway"

# 1. CRDs (server-side, force-conflicts for re-runs)
helm template oci://docker.io/envoyproxy/gateway-crds-helm --version v1.10.0 \
  --set crds.gatewayAPI.enabled=true --set crds.envoyGateway.enabled=true \
  | kubectl apply --force-conflicts --server-side -f -

# 2. Envoy Gateway with the AI Gateway hooks
"$HELM_BIN" upgrade -i eg oci://docker.io/envoyproxy/gateway-helm --version v1.10.0 \
  -n envoy-gateway-system --create-namespace \
  -f "$ROOT/agent-router/aieg-eg-values.yaml"

# 3. AI Gateway CRDs + controller
"$HELM_BIN" upgrade -i aieg-crd oci://docker.io/envoyproxy/ai-gateway-crds-helm \
  --version v1.3.0 -n envoy-ai-gateway-system --create-namespace
"$HELM_BIN" upgrade -i aieg oci://docker.io/envoyproxy/ai-gateway-helm \
  --version v1.3.0 -n envoy-ai-gateway-system

# 4. Demo route: model "slurm-tiny-llama" -> the interLink shadow service
#    (incl. the ReferenceGrant — see manifests.yaml comments)
k apply -f "$ROOT/agent-router/manifests.yaml"

wait_for 240 "gateway pods Ready" \
  k wait --for=condition=Ready --all --timeout=4m pods -n envoy-gateway-system \
      -l gateway.envoyproxy.io/owning-gateway-name=slurm-gateway
log "L5 ok"
