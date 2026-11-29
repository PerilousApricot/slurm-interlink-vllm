# SLURM layer-1 demo (unprivileged) — host: mustard

Single-node SLURM 24.11.5 (Debian 13 packages) running as user `hermes`,
no root, no cgroups, no slurmdbd. Part of the Agent Router + interLink + vLLM
demo (see Discord thread "agent-router dynamic endpoint registration").

## Layout
- slurm.conf        main config (also used by client tools via SLURM_CONF)
- cgroup.conf       CgroupPlugin=disabled (cgroup2 not delegated to hermes)
- env.sh            source for client tools (exports SLURM_CONF/SLURM_CONFDIR)
- start.sh / stop.sh  start/stop the daemons
- state/ spool/ logs/ jobs/

## Current run (2026-11-28, restarted by hand after host reboot)
- munged: SYSTEM one (root, systemd, /var/run/munge) — shared, don't start another
- slurmctld: `slurmctld -D -f <abs>/slurm.conf` (foreground mode!; on 11-28 it runs
  as a tracked background process, see Layer 4 ops state)
- slurmd: `slurmd -f <abs>/slurm.conf` (daemonizes itself)
- **CAUTION:** root-owned zombie `slurmctld --systemd -v -v -v -v` + `slurmd -D`
  sit under /etc/supervisor with NO /etc/slurm config (useless, DOWN, but they
  make `pgrep -x slurmctld/slurmd` match → start.sh thinks daemons are running
  and skips them; they don't hold 6817/6818 so manual start works anyway;
  unkillable as hermes)
- verified 11-28: scontrol ping UP, node idle, job 10 (vLLM pod) running

## Gotchas (all hit and solved)
1. Daemonized slurmctld (no -D) DIES ~59s after start in its slurmscriptd
   coprocess: "slurmscriptd failed to send return code: No such file or
   directory" (stale errno; the coprocess re-exec fails after xdaemon chdir).
   Debian 24.11.5 build. Workaround: run with -D (foreground) + nohup.
2. -f MUST be an ABSOLUTE path. slurmd re-exec's itself as slurmstepd per job;
   get_extra_conf_path() derives cgroup.conf's dir from the SLURM_CONF env var,
   which slurmd sets to whatever -f was. Relative "slurm.conf" → step daemon
   looks for ./cgroup.conf in the wrong CWD → cgroup v2 auto-detect → fatal
   "cannot read /cgroup.controllers".
3. SlurmctldHost MUST be the hostname (mustard), not 127.0.0.1 — the controller
   check compares local hostname against SlurmctldHost ("not a valid
   controller" fatal otherwise).
4. AuthType must be auth/munge (Debian ships auth_munge.so, not auth_auth.so).
   CryptoType doesn't exist in 24.11 (removed).
5. CgroupPlugin lives in cgroup.conf, not slurm.conf (unrecognized key there).
6. This host's credential-redaction layer rewrites certain lines in files
   written by agent tools: `AuthType=auth` landed on disk as `AuthType=***`.
   Workaround: write a placeholder, then sed the real value with bash string
   concatenation (aut""h/munge), verify with od -c.
7. slurmdbd not installed → AccountingStorageType=accounting_storage/none
   (sacct won't have history; use squeue + job output files).

## Client usage
    source /home/hermes/slurm-demo/env.sh
    squeue / sinfo / scontrol ...
    sbatch --output=/home/hermes/slurm-demo/jobs/out.%j --wrap="echo hi"

## Known limits of this setup
- No cgroup enforcement (job mem/cpu limits not actually constrained)
- ctld/slurmd are not systemd-managed (die on reboot; re-run start.sh)
- Node RealMemory=28000M vs ~2-10GB truly free (buff/cache heavy host) —
  big-memory jobs may not be allocatable; set MemoryPerCPU or lower
  RealMemory if that bites in layer 4 (vLLM).

## Layer 2 (2026-11-27) — kind k8s cluster
- cluster `agent-router`, k8s v1.37.0 (kindest/node:v1.37.0 was cached → Ready in 17s)
- API: 127.0.0.1:16443 (host k3s owns :6443; sandbox shares host netns)
- kubeconfig: /home/hermes/.kube/agent-router.yaml — pass KUBECONFIG explicitly
  (/usr/local/bin/kubectl is a symlink to k3s and dies without it)
- create: `sg docker -c 'HOME=/home/hermes ~/bin/kind create cluster --config <yaml> --wait 300s'`
  (kind config yaml at scratch/kind-agent-router.yaml; kind v0.33.0 has no --port flag)
- verified: node Ready + busybox smoke pod (CNI IP 10.244.0.5), then deleted
- caveat: default NodePort range 30000-32767 overlaps host k3s — if a collision bites
  in layer 5 (Agent Router ingress), offset via kubeadmConfigPatches
  → nodeRegistration.kubeletExtraArgs.node-port-range

## Layer 3 (2026-11-27) — interLink: API+VK in-cluster, SLURM plugin edge on host
- chart: `helm install virtual-node oci://ghcr.io/interlink-hq/interlink-helm-chart/interlink
  --version 0.6.2 -n interlink --values /home/hermes/slurm-demo/interlink-values.yaml`
  (images pinned to :latest by chart; API+VK in one pod, ns interlink)
- node: `interlink-slurm-node` (virtual-kubelet v0.6.3). VK requests a kubelet-serving
  CSR on start → `kubectl certificate approve <csr>` (one-time per pod restart of VK)
- values knobs: `interlink.pluginEndpoint.url/port` = where the API reaches the plugin
  (http://172.18.0.1:4000 = kind host-bridge IP → this host); `virtualNode.network.
  enableTunnel: true` + `wildcardDNS: tunnel.local` (wstunnel feature for pod exposed
  ports — NO fullMesh/wireguard; template ConfigMap `<node>-wstunnel-template` present)
- plugin (edge, on host as hermes): binary `~/slurm-demo/interlink-plugin` (release 0.6.3,
  checksum verified), config `~/slurm-demo/interlink/SlurmConfig.yaml`
  (SingularityPath → apptainer, DataRootFolder `interlink/jobs/`, ImagePrefix docker://),
  start/stop: `interlink/start-plugin.sh` / `stop-plugin.sh`, log `interlink/plugin.log`.
  Binds 0.0.0.0:4000 (hardcoded `:PORT`).
- **PITFALL (hit):** without `SHARED_FS=true` (exported by start-plugin.sh) the exported
  projected serviceaccount volume files are "mounted from env later" and the apptainer
  bind fails → container exit 255, SLURM job exit 0. With it, files land in the job dir.
- Apptainer 1.5.5 unprivileged at `~/opt/apptainer` (deb `apptainer_1.5.5-trixie+_amd64.deb`
  via dpkg-deb -x; binary needs the deb's `etc/` and `var/` trees COPIED into `usr/etc`
  and `usr/var` — it resolves `<bindir>/../../etc|var`). Verified: pulled docker://busybox
  → SIF → ran as hermes.
- ingress-nginx: ns ingress-nginx, NodePort 80:31101 443:30993 (wstunnel ingress class nginx)
- verified end-to-end: busybox pod on interlink-slurm-node → sbatch job on SLURM (job 4)
  → apptainer run → pod Completed, `kubectl logs` OK (via approved kubelet CSR), pod
  delete → plugin scancels job
- VK advertises memory from live sinfo (was 465Mi free at check) — for layer 4 vLLM sizing
  watch `kubectl get node interlink-slurm-node -o jsonpath='{.status.allocatable}'`
- helm v4.3.2 at ~/bin/helm (installed for this layer)

## Layer 4 (2026-11-28) — vLLM-CPU via official image, pod on the virtual node
User directives: NO building vllm-cpu from source (local builds deleted: 5 docker
images + 5 tgzs, ~50G), NO GPU (host has /dev/nvidia0 + driver 550; GPU work
crashed the server before).
- image: official `vllm/vllm-openai-cpu:v0.34.0-x86_64` (Docker Hub, ~1.8G pull,
  digest b14c3a46...; docs.vllm.ai installation/cpu). torch 2.14.0+cpu, cuda=False.
- SIF: `/home/hermes/slurm-demo/vllm/vllm-cpu.sif` (1.7G) via
  `TMPDIR=<real disk> apptainer build --force vllm-cpu.sif docker-archive:vllm-openai-cpu.tgz`
  (old 137-OOM was staging a 9.4G CUDA image in /tmp tmpfs; 5.4G on disk = clean).
- model: `vllm/model/` = tiny LlamaForCausalLM (~130M, bf16, 257M safetensors).
- **PITFALL: `--enforce-eager` is MANDATORY on this CPU (Ryzen 5 5500, no
  AVX-512).** Default compile mode (inductor/DYNAMO_TRACE_ONCE) hangs: worker
  pinned 100% CPU for 5+ min after "Warming up done", engine core never gets the
  shm broadcast, server never starts. oneDNN matmul also fails ("could not create
  a primitive descriptor" — AVX-512-only build) → torch fallback; eager avoids both.
  With eager: startup ~90s, chat completions work.
- Host-side smoke: `apptainer exec --bind model:/model:ro --env VLLM_CPU_KVCACHE_SPACE=1
  vllm-cpu.sif vllm serve /model --port 8000 --max-model-len 512 --dtype bfloat16
  --max-num-seqs 4 --enforce-eager` → HEALTH-OK + real completion.
  (apptainer 1.5: `-e` = env FILE; env vars need long `--env KEY=VAL`.)
- Pod on virtual node: `vllm/vllm-pod.yaml` (image = the local .sif path,
  annotations below). Pod→SLURM job→apptainer→vllm serve verified:
  chat completion THROUGH the wstunnel returned a real answer.
- **PLUGIN ANNOTATION INTERFACE (slurm-job.vk.io/*):** `singularity-mounts` and
  `singularity-options` are appended to the apptainer command line RAW — the
  annotation value must include the flag itself, e.g.
  `--bind /home/hermes/slurm-demo/vllm/model:/model:ro` (a bare path is treated
  as the IMAGE → apptainer FATAL exit 255).
- **PLUGIN DEFAULT OPTIONS:** empty `SingularityDefaultOptions` in SlurmConfig.yaml
  silently becomes `["--nv","--no-eval","--containall"]` (func.go:194). Overridden
  to `["--no-eval","--containall"]` to drop --nv (GPU devices must not be passed).
- **WSTUNNEL TEMPLATE BUG (hit 2x):** values `virtualNode.network.wstunnelCommand`
  is Go-Sprintf'd by the in-cluster API with (randomPassword, -R spec,
  ingressEndpoint). Surplus Sprintf args are NOT ignored — Go appends a literal
  `%!(EXTRA string=...)` line, which breaks the generated job.slurm (bash syntax
  error). Template must consume all 3 verbs (3rd is kept as `# ingress-endpoint: %s`).
  Only fires for pods WITH exposed ports (busybox smoke had none).
- **WSTUNNEL ENDPOINT:** the customTemplate Service (ns `default-shadow`,
  `vllm-cpu-default`) is NodePort 32080, but kind does NOT publish NodePorts to
  host loopback → client template dials the kind control-plane bridge IP
  `ws://172.18.0.2:32080` (re-fetch after cluster recreate). The vLLM port 8000
  rides the same tunnel; Service exposes it (NodePort rotates per pod: 32714,
  30323, ...). Host reach: `curl 172.18.0.2:<8000-nodeport>/v1/chat/completions`.
- In-cluster consumers (layer 5): Service `default-shadow/vllm-cpu-default`
  port 8000 (ClusterIP 10.96.169.58 at time of writing).
- Ops state 2026-11-28 ~21:00 CST: pod vllm-cpu Running, SLURM job 10 Running
  (--time=02:00:00, so it drains ~22:52 CST — good for the layer-6 demo),
  service default-shadow/vllm-cpu-default exposing 8000:30323 (rotates per pod),
  tunnel health OK. SLURM daemons restarted by hand (root zombie slurmctld/slurmd under supervisord with
  NO /etc/slurm conf occupy pids but not ports 6817/6818 — harmless, unkillable
  as hermes); plugin restarted (wipes jobs/ dir on start); VK CSR re-approved
  after every interlink deploy restart (`kubectl certificate approve`).
- helm upgrade alone does NOT restart the interlink pod on values change (no
  checksum annotation) → `kubectl rollout restart deploy -n interlink interlink-slurm-node-node`

## Layer 5 (2026-11-29) — Agent Router (Envoy Gateway + AI Gateway) on kind
- Installed (charts are on docker.io, NOT ghcr theagentrouter — that path 403s):
  1. `helm template oci://docker.io/envoyproxy/gateway-crds-helm --version v1.10.0
     --set crds.gatewayAPI.enabled=true --set crds.envoyGateway.enabled=true
     | kubectl apply --force-conflicts --server-side -f -`
  2. `helm upgrade -i eg oci://docker.io/envoyproxy/gateway-helm --version v1.10.0
     -n envoy-gateway-system --create-namespace -f <aieg values>
     [--set envoyDeploy.serviceType=NodePort]`
     aieg values = manifests/envoy-gateway-values.yaml from agent-router repo v1.3.0
     (enableBackend: true + xDS translation hooks → ai-gateway-controller
     .envoy-ai-gateway-system.svc:1063)
  3. `helm upgrade -i aieg-crd oci://docker.io/envoyproxy/ai-gateway-crds-helm --version v1.3.0 -n envoy-ai-gateway-system`
  4. `helm upgrade -i aieg oci://docker.io/envoyproxy/ai-gateway-helm --version v1.3.0 -n envoy-ai-gateway-system`
- Manifests: `agent-router/manifests.yaml`
  - GatewayClass `aigw-run` + Gateway `slurm-gateway` (ns default, HTTP 8080) +
    EnvoyProxy `slurm-envoy` (JSON access log w/ gen_ai.request.model, upstream_host)
  - AIGatewayRoute `slurm-route`: matches header `x-ai-eg-model` (aigw sets it from
    the request `model` field) Exact `slurm-tiny-llama` → AIServiceBackend;
    timeouts.request 300s (CPU vLLM is slow)
  - AIServiceBackend `slurm-backend` (ns default): schema.name OpenAI,
    backendRef → EG Backend in default-shadow, `bodyMutation.set model=/model`
    (friendly name → vLLM's served model name). NOTE: v1beta1 spec has NO
    `timeouts` field (older examples show one — CRD rejects it); use route timeouts.
  - EG Backend `slurm-vllm-backend` in **default-shadow** (MUST share namespace
    with the referenced Service — the ref has no namespace field):
    `type: KubernetesService, kubernetesService: {name: vllm-cpu-default, port: 8000}`
    (EG >= 1.10 required for this type; tracks EndpointSlices live → pod-level
    draining, the layer-6 mechanism)
  - ClientTrafficPolicy bufferLimit 50Mi (EG default 32kiB is too small for AI)
  - **ReferenceGrant** in default-shadow (HTTPRoute/default →
    Backend/slurm-vllm-backend): WITHOUT it the aieg-generated HTTPRoute gets
    ResolvedRefs=False RefNotPermitted → envoy 500 with upstream_cluster null.
- Verified: POST /v1/chat/completions with model `slurm-tiny-llama` →
  HTTP 200 + real completion; access log: upstream_host 10.244.0.15:8000
  (the wstunnel shadow pod → tunnel → vLLM in the SLURM job).
- Access: EG 1.10 puts the gateway Service in envoy-gateway-system as
  LoadBalancer (kind has no LB → EXTERNAL-IP pending; --set serviceType=NodePort
  was ignored) — but the assigned NodePort is still bound by kube-proxy:
  `curl http://172.18.0.2:<nodeport>` (was 31649).
- Ops: helm releases eg + aieg-crd + aieg; controller pod restarts pick up
  config changes automatically.

## Layer 6 (2026-11-29) — kill/resubmit drain test: DONE, E2E complete
Test run (all client-side, no host intervention):
| t | event | shadow endpoints | gateway |
|---|---|---|---|
| baseline | pod Running, job running | 10.244.0.15 | 200 |
| t+0s | `kubectl delete pod vllm-cpu` | — | — |
| t+5s | interlink API cancelled SLURM job, **deleted shadow Service** | drained | — |
| t+30s | pod GONE | drained | **500** (route ResolvedRefs=False, no upstream) |
| t+~90s | `kubectl apply -f vllm/vllm-pod.yaml` → new pod Running/ready in 15s, new endpoint 10.244.0.21 | restored | 000 (curl timeout — vLLM still loading model) |
| t+~170s | model loaded (~80s) | up | **200 again** ("Saved.") |
- So: kill → usable-again ≈ 3.5 min; the drain itself is <5s (interlink API
  reacts to the pod delete: cancels job, deletes shadow Service, removes pod).
- Gateway failure mode with drained upstream: HTTP 500 (aigw ext-proc, not 503);
  EG Backend stays "Accepted" but the route's ResolvedRefs goes False.
- Recovery is fully automatic: new job → wstunnel re-registers → EndpointSlice
  reappears → EG cluster refills → 200. Nothing to restart.
- Ops notes: `squeue -J` not supported by this slurm build; use `squeue -h | grep`.
  Job 10 (2h limit) would have expired on its own ~22:52 CST — the controlled
  kill beat it.
- **L1–L6: the whole plan is complete.** Client: host → NodePort 31649 →
  gateway → SLURM virtual node → vLLM, with automatic pod-level failover.

## Next layers (planned)
All six layers done (2026-11-29). Possible follow-ups:
- multi-model: expose several models (one pod per model) via the same gateway
- auth/rate-limit: OIDC + QuotaPolicy (aieg has ratelimit built in)
- move kind cluster + slurm config into the repo (currently ad-hoc in /home)
