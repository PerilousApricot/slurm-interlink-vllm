#!/usr/bin/env bash
# Layer 6: E2E verification.
#  - discovers the gateway's NodePort (EG 1.10 places the svc in
#    envoy-gateway-system; kind has no LB, so we dial the kind bridge IP)
#  - polls until chat completions return HTTP 200
#  - with DRAIN_TEST=1: kill the pod, confirm the gateway drops, resubmit,
#    confirm recovery (the layer-6 failover demonstration)
source "$(dirname "$0")/common.sh"

log "L6: E2E test"

NP=$(k -n envoy-gateway-system get svc \
  -l gateway.envoyproxy.io/owning-gateway-name=slurm-gateway \
  -o jsonpath='{.items[0].spec.ports[0].nodePort}' 2>/dev/null)
[ -n "$NP" ] || die "no gateway NodePort found"
NODEIP=$(d inspect "$KIND_CLUSTER-control-plane" \
  -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' 2>/dev/null || true)
NODEIP="${NODEIP:-172.18.0.2}"
URL="http://$NODEIP:$NP"
echo "  gateway: $URL"

probe() {
  # curl prints 000 itself on failure — don't double it with a fallback echo
  curl -s -m 120 -o /tmp/l6-probe.json -w '%{http_code}' \
    "$URL/v1/chat/completions" -H 'Content-Type: application/json' \
    -d '{"model":"slurm-tiny-llama","messages":[{"role":"user","content":"Say one short sentence."}],"max_tokens":32}' \
    2>/dev/null || true
}

wait_for_200() { # wait_for_200 <timeout-seconds>
  local end=$((SECONDS + $1))
  while true; do
    local code; code=$(probe)
    echo "  t+${SECONDS}s: HTTP $code"
    [ "$code" = "200" ] && return 0
    [ "$SECONDS" -ge "$end" ] && die "gateway never returned 200 (last: $code)"
    sleep 20
  done
}

log "waiting for HTTP 200 (model load ~90s)..."
wait_for_200 600
python3 -c "import json;d=json.load(open('/tmp/l6-probe.json'));print('  completion:', d['choices'][0]['message']['content'][:100])"

if [ "${DRAIN_TEST:-0}" = "1" ]; then
  log "drain test: killing pod..."
  k delete pod vllm-cpu -n default --wait=false
  # RACE: applying while the old pod is still terminating makes kubectl
  # "configure" the dying resource instead of creating the new one (the pod
  # then simply vanishes and the gateway never recovers). Wait for it to be
  # fully gone first.
  wait_for 180 "old pod fully gone" \
    bash -c "! kubectl -n default get pod vllm-cpu >/dev/null 2>&1"
  code=$(probe); echo "  drained probe: HTTP $code (expect 500 — no upstream)"
  k apply -f "$ROOT/vllm/vllm-pod.yaml"
  log "resubmitted — waiting for recovery..."
  wait_for_200 600
  log "drain test: recovered"
fi

log "L6 ok — E2E verified"
