---
name: cluster-manifest-render
description: Render a workload cluster's Cluster API + CAPMOX manifest set from templates and a per-cluster values.env, with IP-pool invariants enforced before anything is written.
inputs:
  - clusters/<name>/values.env with the documented lowercase keys
  - A set of *.tmpl.yaml templates (shipped reference set in templates/)
outputs:
  - clusters/<name>/{cluster,control-plane,workers,metallb}.yaml
preconditions:
  - python3 with PyYAML on PATH
  - values.env defines every required key and cluster_name matches the directory
---

# cluster-manifest-render

Turn a single small `values.env` into the four manifests CAPMOX needs to stand
up a workload cluster, with the IP layout validated **before** any file is
written. If the VIP, node pool, MetalLB pool, and DHCP reserve aren't a clean
disjoint partition with gaps, nothing is emitted — you never get a
half-rendered cluster that fails halfway through `kubectl apply`.

The renderer is deliberately boring: pure bash plus a tiny Python regex for
`{{ .key }}` substitution. No Helm, no `gomplate`, no `envsubst`. That keeps a
GitOps repo's only render dependency at "python3 + PyYAML", which is already
present anywhere `kubectl` lives.

---

## The GitOps layout this assumes

```
<repo-root>/
├── _templates/                     # your templates (copy from this skill's templates/)
│   ├── cluster.tmpl.yaml
│   ├── control-plane.tmpl.yaml
│   ├── workers.tmpl.yaml
│   └── metallb.tmpl.yaml
└── clusters/
    └── <name>/
        ├── values.env              # the per-cluster inputs
        ├── cluster.yaml            # rendered output
        ├── control-plane.yaml
        ├── workers.yaml
        └── metallb.yaml
```

You can also keep templates anywhere and pass `--templates <dir>`; by default
the script reads `_templates/` at the repo root.

---

## The `values.env` contract

A complete example (also used by the test suite):

```bash
cluster_name=example
k8s_version=v1.33.3

os_image=ubuntu-2404-kube-v1.33.3
source_node=pve1
template_id=130

cp_replicas=3
cp_cpus=4
cp_memory_mib=8192
cp_disk_storage=local-lvm        # per-node local SSD — good for etcd
cp_disk_size_gb=50

worker_replicas=3
worker_cpus=8
worker_memory_mib=16384
worker_disk_storage=nfs-shared   # shared storage — enables live-migration
worker_disk_size_gb=80

vip=192.168.1.30
pod_cidr=10.244.0.0/16
service_cidr=10.96.0.0/12

node_pool_start=192.168.1.31
node_pool_end=192.168.1.38

metallb_pool_start=192.168.1.40
metallb_pool_end=192.168.1.79

dhcp_reserve_start=192.168.1.100
dhcp_reserve_end=192.168.1.199
```

Keys are lowercase because they map directly onto the `{{ .key }}` placeholders
in the templates — the renderer `source`s the file, so each shell variable name
*is* the placeholder key.

`proxmox-ip-scan` can populate the four IP blocks (`vip`, `node_pool_*`,
`metallb_pool_*`, `dhcp_reserve_*`) for you by scanning a subnet.

---

## The IP-pool invariants

Four roles share one subnet and must never collide:

| Role | Key(s) | Purpose |
|---|---|---|
| **VIP** | `vip` | kube-vip control-plane endpoint (single IP) |
| **Node pool** | `node_pool_start/end` | static addresses CAPMOX assigns to machines |
| **MetalLB pool** | `metallb_pool_start/end` | LoadBalancer Service addresses |
| **DHCP reserve** | `dhcp_reserve_start/end` | left to your router's DHCP |

Before writing, the renderer asserts:

1. **Disjoint** — no two of `{VIP, node, MetalLB, DHCP}` overlap.
2. **Gap rule** — at least one free address between the node pool and the
   MetalLB pool, and between the MetalLB pool and the DHCP reserve. Gaps make
   future expansion safe without renumbering.
3. **MetalLB >= 32** — a Service LB pool smaller than 32 addresses is almost
   always a mistake; the renderer refuses it.

Violations exit `10` and write nothing.

---

## Usage

```bash
# See what would be produced, without touching the filesystem:
./scripts/render.sh --cluster example --dry-run

# Render (won't overwrite existing files):
./scripts/render.sh --cluster example

# Re-render after editing values.env:
./scripts/render.sh --cluster example --force
```

First time in a new repo, seed your templates from this skill:

```bash
mkdir -p _templates
cp skills/cluster-manifest-render/templates/*.tmpl.yaml _templates/
# edit _templates/cluster.tmpl.yaml: set gateway/prefix for your LAN
```

---

## The templates, briefly

- **`cluster.tmpl.yaml`** — `Cluster` + `ProxmoxCluster`. Carries the pod/service
  CIDRs, the control-plane endpoint (VIP), and the `ipv4Config` node-address
  pool. Gateway/prefix are literals — edit them for your LAN.
- **`control-plane.tmpl.yaml`** — `KubeadmControlPlane` + control-plane
  `ProxmoxMachineTemplate`. Storage is set at `spec.template.spec.storage`.
  Prefer a per-node local SSD pool so etcd's `/var/lib/etcd` (on the boot
  volume) gets fast fsync.
- **`workers.tmpl.yaml`** — `MachineDeployment` + worker
  `ProxmoxMachineTemplate`. Prefer shared storage so worker VMs can
  live-migrate; accept slower parallel clones as the tradeoff.
- **`metallb.tmpl.yaml`** — `IPAddressPool` + `L2Advertisement` for the
  Service LoadBalancer range.

> **CAPMOX v1alpha2 note:** `ProxmoxMachineTemplate.spec.template.spec.disks`
> only accepts `bootVolume` — there is no second/etcd disk and no `storage`
> field nested under `bootVolume`. Disk placement is the top-level
> `spec.template.spec.storage`. Any "etcd on its own disk" scheme has to be
> baked into the source VM template, not expressed here.

---

## Testing

The bundled tests render against the shipped templates in a scratch directory —
no GitOps repo required:

```bash
./tests/run-tests.sh
```

Covers: happy-path render + YAML validity + substitution, MetalLB-too-small
rejection, VIP/node overlap rejection, missing-variable rejection, and
dry-run-writes-nothing.

---

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| Exit 10, "overlaps" / "gap rule" | IP ranges collide or touch | Re-carve the ranges (try `proxmox-ip-scan`) so they're disjoint with gaps. |
| Exit 11, "not set in values.env" | A required key is missing/empty | Fill in the key; compare against the example above. |
| Exit 12, "unresolved template placeholder" | Template uses a `{{ .key }}` the renderer doesn't know | Add the key to `values.env` and to `KEY_TO_VAR` in `scripts/render.sh`, or remove it from the template. |
| Exit 13, "exists" | Output already present | Re-run with `--force`. |
| Exit 14, name mismatch | `cluster_name` != directory | Make them match. |

---

## Roadmap

- Promote `gateway`/`prefix` to render variables for multi-subnet setups.
- Optional `kubeconform`/`kubectl --dry-run=server` validation pass.
- Emit a `kustomization.yaml` alongside the four manifests.
