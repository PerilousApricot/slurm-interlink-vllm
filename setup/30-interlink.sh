#!/usr/bin/env bash
# Layer 3: interLink — in-cluster API + virtual node, SLURM plugin edge
# on the host, plus ingress-nginx (wstunnel ingress class).
# The values file (interlink-values.yaml) is the heart of this layer; all
# the template/wstunnel gotchas are explained in its comments and NOTES.md.
source "$(dirname "$0")/common.sh"

log "L3: interLink"

# 1. ingress-nginx (fixed NodePorts, matching the running install)
"$HELM_BIN" repo add ingress-nginx https://kubernetes.github.io/ingress-nginx >/dev/null 2>&1 || true
"$HELM_BIN" repo update >/dev/null 2>&1 || true
"$HELM_BIN" upgrade -i ingress-nginx ingress-nginx/ingress-nginx \
  --version 4.15.1 -n ingress-nginx --create-namespace \
  --set controller.service.nodePorts.http=31101 \
  --set controller.service.nodePorts.https=30993 \
  --wait --timeout 10m

# 2. SLURM plugin (edge, on this host): fetch if missing (checksum-verified),
#    then (re)start it. Fresh jobs/ dir per start (the plugin wipes nothing).
"$ROOT/interlink/get-plugin.sh"
"$ROOT/interlink/stop-plugin.sh" >/dev/null 2>&1 || true
rm -rf "$ROOT/interlink/jobs"; mkdir -p "$ROOT/interlink/jobs"
"$ROOT/interlink/start-plugin.sh"

# 3. interLink API + virtual node (in-cluster)
"$HELM_BIN" upgrade -i virtual-node \
  oci://ghcr.io/interlink-hq/interlink-helm-chart/interlink \
  --version 0.6.2 -n interlink --create-namespace \
  -f "$ROOT/interlink-values.yaml"

# 4. approve the VK's kubelet-serving CSR (required once per VK pod start)
log "waiting for the VK kubelet-serving CSR..."
approved=""
for _ in $(seq 1 30); do
  CSR=$(k certificate list 2>/dev/null | awk '$2 ~ /kubelet-serving/ {print $1; exit}')
  if [ -n "$CSR" ]; then k certificate approve "$CSR" >/dev/null && approved=1 && break; fi
  sleep 10
done
[ -n "$approved" ] || warn "no CSR seen (VK may already be ready)"

wait_for 240 "virtual node interlink-slurm-node Ready" \
  bash -c "kubectl get node interlink-slurm-node -o jsonpath='{.status.conditions[?(@.type==\"Ready\")].status}' 2>/dev/null | grep -q True"
log "L3 ok"
