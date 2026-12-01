# interLink prod deploy — gw30.vm.accre.dev (submit host) + same-subnet k8s

> **Sidecar host: `gw30.vm.accre.dev`** (shared SLURM submit/login host —
> client tools + slurm.conf + munge already live there). Directory names
> `ssam01*/` are historical; their contents are host-agnostic. Only
> requirements: `sbatch` works as `mltfpilot`, CephFS at the same path,
> `:4001` reachable from the k8s nodes. ssam01 has no interLink role.

Deploys the interLink SLURM sidecar on the submit host and the virtual node
(API + virtual-kubelet, helm chart 0.6.2, sidecar 0.6.3) in the prod cluster.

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

## 1. Sidecar account + SLURM client bootstrap (ssam01)

ssam01 is a **submit host, not a SLURM server**: it needs client tools, the
cluster's config, and munge — no slurmctld/slurmd (keep those units disabled).

```bash
apt install slurm-wlm slurm-wlm-basic-plugins munge   # or dnf install slurm munge
# version should match the controller (slurmctld -V); ±1 minor is fine
# copy from an existing login node / site config management:
#   /etc/slurm/slurm.conf        (client finds SlurmctldHost from this)
#   /etc/munge/munge.key         (chown munge:munge; chmod 0400)
systemctl enable --now munge
# mltfpilot must exist here with the SAME uid the cluster knows (LDAP/SSSD =
# automatic; manual = useradd -u <cluster-uid>). Munge signs uids; drift =
# auth failures or wrong-owner files on CephFS.
# firewall: ssam01 -> slurmctld:6817/tcp
scontrol ping && sbatch --wrap='hostname'   # must work as mltfpilot
```

`mltfpilot` must also be a known account **on the cluster side** (munge-authenticated
submit rights), and the real compute nodes need: **apptainer installed** (they run
the containers), CephFS at `/mnt/ceph/home/mltfpilot`, and registry egress OR SIFs
on the shared FS. `ssam01/preflight-check.sh` verifies all of it in one pass.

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

**See-before-you-believe (applies nothing):**
```bash
helm template interlink oci://ghcr.io/interlink-hq/interlink-helm-chart/interlink \
  --version 0.6.2 -n interlink -f k8s/values.yaml | kubectl apply --dry-run=server -f -
```
The server tells you every object it WOULD create and any permission you
lack — the complete blast radius, printed: everything is namespaced to
`interlink` except two narrowly-scoped ClusterRoles and the new node object.
**No existing workload can land on the virtual node** — it carries taint
`virtual-node.interlink/no-schedule`; pods must name it AND tolerate it.

**Staged option:** install WITHOUT `csr-approver.yaml` first and approve the
VK's CSR by hand (`kubectl certificate approve <csr>`) for the first days —
that's exactly how the demo ran. Add the approver once you trust the pattern.

```bash
helm install interlink oci://ghcr.io/interlink-hq/interlink-helm-chart/interlink \
  --version 0.6.2 -n interlink --create-namespace -f k8s/values.yaml
# NOTE the full OCI ref includes the chart name (/interlink) — the bare
# interlink-helm-chart path 404s. For ArgoCD use the https repo instead
# (argocd/application.yaml): https://interlink-hq.github.io/interlink-helm-chart/
# — same chart contents, no OCI weirdness. CLI equivalent:
#   helm repo add interlink https://interlink-hq.github.io/interlink-helm-chart/
#   helm install interlink interlink/interlink --version 0.6.2 \
#     -n interlink --create-namespace -f k8s/values.yaml
kubectl apply -f k8s/csr-approver.yaml     # auto-approves VK serving CSRs
kubectl get nodes                          # interlink-slurm-node Ready within ~2 min
```

### ArgoCD

`argocd/application.yaml` is the Application manifest: multi-source (OCI
chart 0.6.2 + this repo's `values.yaml` + `csr-approver.yaml`), manual-sync
posture until the smoke test passes, then flip on `automated` (prune +
selfHeal). Under Argo:
- changes flow via **git commits to `values.yaml`** → Argo diff shows them;
  the "helm upgrade doesn't restart the VK" trap persists under Argo too —
  values edits that need a pod restart still need `kubectl rollout restart`.
- **rollback = revert the commit** (or `argocd app rollback`); don't
  `helm uninstall` by hand while the app is managed — selfHeal would put it
  back. For full teardown, delete the Application first, then rollback.sh.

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
- **Shared storage = hostPath with the SLURM-side path.** CephFS may be mounted
  under a DIFFERENT name inside k8s (CSI mount paths are irrelevant to
  interLink — nothing on the compute node uses them). In pod specs targeting
  the virtual node, `hostPath.path` and `singularity-mounts` bind sources are
  resolved **on the compute node**, so the canonical string is
  `/mnt/ceph/home/mltfpilot/...`. Data flows naturally between k8s-native
  pods (their own mount name) and SLURM jobs (ours) — same CephFS, two views.
- **Never give a virtual-node pod a PVC.** CSI volumes are never mounted —
  there is no kubelet on the compute node to attach them, and no error is
  raised: the container simply starts with an empty/missing path. Use
  hostPath (above) or configmaps/secrets (those ship as content via the API).
- Images: `docker://...` pulled by apptainer ON THE COMPUTE NODE — nodes need
  registry egress, or host prebuilt SIFs under `/mnt/ceph/home/mltfpilot`
  (CephFS = visible everywhere) and reference the absolute path; ImagePrefix
  only applies to non-absolute image names.

## 8. Rollback

`./rollback.sh k8s` (helm uninstall + approver + node + CSRs) and
`./rollback.sh ssam01` (both service variants). Idempotent; touches nothing
outside the `interlink` namespace / the sidecar unit. Running SLURM jobs are
deliberately NOT cancelled — read `squeue` and decide.
