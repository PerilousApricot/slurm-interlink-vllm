# interLink prod deploy — ssam01.vm.accre.dev + same-subnet k8s

Deploys the interLink SLURM sidecar on `ssam01` and the virtual node (API +
virtual-kubelet, helm chart 0.6.2, sidecar 0.6.3) in the prod cluster.

**Networking decided:** exposed-port pods use the chart's stock wstunnel
ingress path. One DNS requirement: the private record
`*.k8s.vampire  A  <private ingress IP>` must exist (each shadow service
gets host `<svc>-<ns>.k8s.vampire`). Verify: `dig +short foo.k8s.vampire`.
Sizes in `virtualNode.resources` should match `sinfo` output.

## 0. Shared filesystem: CephFS home (already in place)

`/mnt/ceph/home/mltfpilot` is the shared FS — mounted at the same path on
ssam01 and the compute nodes, and jobs run as `mltfpilot`, so the sidecar's
`DataRootFolder=/mnt/ceph/home/mltfpilot/.interlink/jobs` just works (no NFS,
no squash mapping). The one thing to prove before going live: the mount is
actually present+writeable on **every** compute node. Run
`ssam01/preflight-check.sh` as mltfpilot — it checks binaries, SLURM auth,
and submits a real job that touches the path on a compute node.

## 1. Sidecar account (ssam01)

`mltfpilot` must be a real SLURM-capable account: munge-authenticated,
`sbatch`/`scancel`/`squeue` work, and its uid is consistent everywhere the
CephFS home is mounted (it is, by definition, since the home mount is theirs).

## 2. Binary (ssam01)

```bash
VER=0.6.3; ASSET=interlink-sidecar-slurm_Linux_x86_64
curl -fL -o /usr/local/bin/interlink-sidecar-slurm \
  https://github.com/interlink-hq/interlink-slurm-plugin/releases/download/$VER/$ASSET
curl -fsSL https://github.com/interlink-hq/interlink-slurm-plugin/releases/download/$VER/checksums.txt \
  | grep $ASSET | sed "s|-|-/usr/local/bin/interlink-sidecar-slurm|" | sha256sum -c -
chmod 755 /usr/local/bin/interlink-sidecar-slurm
```
(Plugin has its OWN releases repo; the main interlink repo ships no plugin
assets. `interlink/get-plugin.sh` in this repository does the same, pinned.)

## 3. Config + service (ssam01)

> **Rootless option:** `ssam01-user/` does the same install entirely under
> `$HOME` via a `systemctl --user` unit (`./install.sh`, only root touchpoint
> is `loginctl enable-linger`). Pick one variant, not both.

```bash
install -d /etc/interlink
install -m 0644 ssam01/SlurmConfig.yaml /etc/interlink/SlurmConfig.yaml
# CHECK paths first: command -v sbatch scancel squeue sinfo apptainer
install -m 0644 ssam01/interlink-sidecar.service /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now interlink-sidecar
systemctl status interlink-sidecar --no-pager
ss -tlnp | grep 4001     # must be listening
```

## 4. Firewall the sidecar port — it has NO authentication

With `OAUTH.enabled: false` anything that can reach `:4001` can create and
cancel SLURM jobs. Only the k8s nodes' API-pod egress needs it:

```bash
# nftables example — allow the k8s node CIDR, drop the rest
nft add rule inet filter input iifname "!" "lo" tcp dport 4001 \
  ip saddr <K8S_NODES_CIDR> accept
nft add rule inet filter input tcp dport 4001 drop
```
(Also make sure ssam01 + all compute nodes can reach the ingress on **:80** —
that's where wstunnel clients dial back, via `<svc>-<ns>.k8s.vampire`. No
NodePorts needed with the stock ingress template.)

## 5. Virtual node (k8s)

```bash
helm install interlink oci://ghcr.io/interlink-hq/interlink-helm-chart/interlink \
  --version 0.6.2 -n interlink --create-namespace -f k8s/values.yaml
kubectl apply -f k8s/csr-approver.yaml     # auto-approves VK serving CSRs
kubectl get nodes                          # interlink-slurm-node Ready within ~2 min
```

Helm-chart pitfalls we validated the hard way:
- `helm upgrade` does NOT restart the VK pod on values change →
  `kubectl rollout restart deploy -n interlink <vk-deploy>` manually.
- Every VK pod restart creates a fresh kubelet-serving CSR (handled by
  csr-approver.yaml; without it: pods run but logs/status die).
- `wstunnelCommand` in values.yaml is Go-Sprintf'd with exactly 3 verbs
  (password, -R spec, ingress host) — the current command consumes all three
  as `ws://%s:80`; trimming it to 2 verbs makes Go append a literal
  `%!(EXTRA ...)` line to the generated job script, which breaks bash.

## 6. Verify end-to-end

```bash
kubectl run il-smoke --rm -it --restart=Never \
  --image=docker://busybox:latest \
  --overrides='{"apiVersion":"v1","spec":{"template":{"metadata":{"annotations":{"slurm-job.vk.io/flags":"--time=00:02:00"}}},"nodeName":"interlink-slurm-node","tolerations":[{"key":"virtual-node.interlink/no-schedule","operator":"Exists","effect":"NoSchedule"}]}}' \
  --command -- echo hello-from-slurm
```
Expect: `squeue` on ssam01 shows the job; pod logs return `hello-from-slurm`;
`kubectl delete pod` ⇒ job `scancel`s. Then test an exposed-port pod (vLLM-style):
a `<svc>-<ns>.k8s.vampire` Ingress + Running wstunnel Deployment appear, and
the port is reachable in-cluster via the shadow Service (ClusterIP) — and from
ssam01 through the ingress, i.e. `curl http://<svc>-<ns>.k8s.vampire/...`.

## 7. Pod-author rules (send to users)

- Always set CPU/memory **limits** — no cpu limit ⇒ 1 CPU, no memory limit ⇒ 1 MiB.
- Apptainer: no docker entrypoints; always give explicit `command`.
- Annotations use the `slurm-job.vk.io/*` prefix (`flags`, `singularity-mounts`,
  `singularity-options`, `pre-exec`, `flavor`, ...). `singularity-mounts`/
  `singularity-options` values are appended to the apptainer line RAW —
  include the flag itself, e.g. `--bind /path:/path:ro`.
- Images: `docker://...` pulled by apptainer ON THE COMPUTE NODE — nodes need
  registry egress, or host prebuilt SIFs under `/mnt/ceph/home/mltfpilot`
  (CephFS = visible everywhere) and reference the absolute path; ImagePrefix
  only applies to non-absolute image names.
