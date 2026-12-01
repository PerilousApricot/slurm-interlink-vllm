# SLURM + interLink + vLLM + Agent Router — single-host demo

An LLM served **on a SLURM compute node**, addressed through a
**Kubernetes-style API**. A client that only knows Kubernetes talks to an
Envoy Gateway (Agent Router); requests for model `slurm-tiny-llama` are
routed to a pod that lives on a **virtual SLURM node** — the pod's job runs
on this host's unprivileged SLURM cluster via the interLink SLURM plugin,
and vLLM (CPU) serves the model inside it, reached through a wstunnel.

```
client
  │  POST /v1/chat/completions  {"model": "slurm-tiny-llama"}
  ▼
Envoy Gateway (Agent Router)            kind cluster "agent-router" (:16443)
  │  AI Gateway ext-proc: model routing + body rewrite (model → /model)
  │  EG Backend type=KubernetesService → tracks EndpointSlices live
  ▼
Service default-shadow/vllm-cpu-default:8000   (created per pod by interLink)
  │  wstunnel (per-pod reverse tunnel)
  ▼
SLURM job on this host (unprivileged slurmctld/slurmd, munge)
  │  apptainer exec
  ▼
vLLM-CPU (official vllm/vllm-openai-cpu image, --enforce-eager)
```

Failover is automatic: kill the pod → the SLURM job is cancelled, the shadow
Service is deleted, the gateway has no upstream (HTTP 500); resubmit the pod
→ new job → new tunnel → endpoints reappear → HTTP 200. Measured ~3.5 min
kill-to-usable, fully client-side.

## Layout

| path | what |
|---|---|
| `slurm.conf`, `cgroup.conf`, `env.sh`, `start.sh`, `stop.sh` | L1 — unprivileged SLURM |
| `kind/kind-agent-router.yaml` | L2 — kind cluster config |
| `interlink-values.yaml`, `interlink/` | L3 — interLink (values + SLURM plugin edge) |
| `vllm/vllm-pod.yaml`, `vllm/get-sif.sh`, `vllm/get-model.sh` | L4 — vLLM-CPU pod |
| `agent-router/manifests.yaml`, `agent-router/aieg-eg-values.yaml` | L5 — Envoy Gateway + AI Gateway |
| `setup/00..60-*.sh`, `setup/teardown.sh` | per-layer scripts (idempotent) |
| `Makefile` | `make all` / `make l1..l6` / `make test` / `make drain-test` / `make teardown` |
| `NOTES.md` | **the deep operational notes** — every gotcha hit and solved |

## Prerequisites (host "mustard" profile)

- Debian 13, user with **no root**: `slurmctld`/`slurmd`/`sbatch` packages,
  system `munged` running (root, systemd, `/var/run/munge`)
- `docker` (group access), `kind`, `helm`, `kubectl`
- Unprivileged Apptainer 1.5.5 at `~/opt/apptainer`
  (deb `apptainer_1.5.5-*-amd64.deb`, `dpkg-deb -x`, then copy the deb's
  `etc/` and `var/` trees into `usr/etc` and `usr/var` — the binary resolves
  `<bindir>/../../etc|var`)
- AVX2 CPU; **no AVX-512** (that's why `--enforce-eager` is mandatory)

## Quickstart

```bash
make all          # L0 checks → L1 SLURM → L2 kind → L3 interLink → L4 vLLM → L5 gateway → L6 E2E
make drain-test   # E2E + kill/resubmit failover demonstration
make teardown     # remove everything (cluster, releases, plugin, SLURM)
```

Individual steps are idempotent — re-run a layer anytime (`make l3` etc.).

Talk to it (NodePort rotates per cluster — the L6 script prints it; or:
`kubectl -n envoy-gateway-system get svc -l
gateway.envoyproxy.io/owning-gateway-name=slurm-gateway -o
jsonpath='{.items[0].spec.ports[0].nodePort}'`):

```bash
curl http://172.18.0.2:<nodeport>/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"slurm-tiny-llama","messages":[{"role":"user","content":"hi"}]}'
```

## The model

`vllm/model/` holds a ~130M `LlamaForCausalLM` checkpoint (SmolLM2-derivative
DPO fine-tune — an HF-internal experiment `smollm2-135M-8k-lc100k-dpo-ultaf`;
it is not published as a standalone HF repo). The 269 MB weights are **not**
committed; `vllm/get-model.sh` handles three cases:

1. weights already on disk → done
2. `HF_MODEL_REPO=<org/repo> make l4` → download any HF repo you prefer
3. otherwise → `vllm/generate-weights.py` synthesizes random weights from the
   committed `config.json` (gibberish output, identical stack behavior)

## Moving the repo

The SLURM/interlink/vllm configs carry absolute paths (this host's layout).
If you relocate the checkout:

```bash
make rewire DEST=/new/path
```

## Production deployment

`interlink-prod/` is the distillation of this demo into a real two-host site
layout: the interLink SLURM sidecar running on a submit host, and the virtual
node + API deployed as a Helm release in a separate Kubernetes cluster behind
a private ingress. It carries the pinned version triple, the wstunnel ingress
values, a preflight check, and the systemd/csr-approver units. See
[interlink-prod/README.md](interlink-prod/README.md).


## Known limits

- No cgroup enforcement (cgroup2 not delegated to the user) — job memory/CPU
  limits are advisory only
- SLURM daemons are not systemd-managed — they die on reboot; re-run `make l1`
- The vLLM job carries a 2 h SLURM time limit (`vllm-pod.yaml`) — it
  self-drains; re-apply the pod to resubmit
- Full gotcha list: see **NOTES.md** (layers 1–6)
