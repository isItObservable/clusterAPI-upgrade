---
name: cluster-manifest-render
description: Render Cluster API + CAPMOX manifests for a workload cluster from `*.tmpl.yaml` templates and a per-cluster `values.env`, enforcing IP-pool invariants (VIP / node pool / MetalLB pool / DHCP reserve are disjoint, gapped, and the MetalLB pool is large enough) before writing anything. Use when the user asks to render cluster manifests, regenerate a cluster's YAML, materialize a values.env, or templatize Cluster/ProxmoxCluster/KubeadmControlPlane/MachineDeployment/MetalLB. Do NOT use to commit/PR the result (that's cluster-manifest-commit) or to discover free IPs (that's proxmox-ip-scan).
license: Apache-2.0
---

# cluster-manifest-render

Render the manifest set for one workload cluster — `cluster.yaml`,
`control-plane.yaml`, `workers.yaml`, `metallb.yaml` — from a set of
`*.tmpl.yaml` templates and a per-cluster `values.env`. The renderer **fails
closed**: it validates the IP partition first and will not write a partial set.

## When to invoke

- Bootstrapping a new workload cluster directory.
- Updating an existing cluster (replica counts, K8s version, IP ranges, storage).
- After a template change, to re-materialize every cluster that uses it.

## When NOT to invoke

- Committing / opening a PR for the rendered files — that's `cluster-manifest-commit`.
- Discovering free IPs — run `proxmox-ip-scan` **first** to populate the IP keys
  in `values.env`, then render.

## Inputs

A `clusters/<name>/values.env` with **all** of these lowercase keys (they map
1:1 to the `{{ .key }}` placeholders in the templates):

| Key | Used by |
|---|---|
| `cluster_name` | all (must equal the directory name) |
| `k8s_version` | control-plane, workers (e.g. `v1.33.3`) |
| `os_image`, `source_node`, `template_id` | control-plane, workers (golden template) |
| `cp_replicas`, `cp_cpus`, `cp_memory_mib`, `cp_disk_storage`, `cp_disk_size_gb` | control-plane |
| `worker_replicas`, `worker_cpus`, `worker_memory_mib`, `worker_disk_storage`, `worker_disk_size_gb` | workers |
| `vip` | cluster, control-plane endpoint |
| `pod_cidr`, `service_cidr` | cluster |
| `node_pool_start`, `node_pool_end` | cluster (`ipv4Config` node addresses) |
| `metallb_pool_start`, `metallb_pool_end` | metallb |
| `dhcp_reserve_start`, `dhcp_reserve_end` | invariant checks only |

Templates are read from `_templates/` in the repo root by default, or from a
directory passed with `--templates`. Reference templates ship in this skill's
`templates/` directory — copy them into your repo's `_templates/` and adjust
the gateway/prefix and storage pool names to your environment.

## Invariants (checked before any file is written)

Let `S` = `vip`, `V` = node pool, `M` = MetalLB pool, `D` = DHCP reserve:

1. **Disjoint** — `S`, `V`, `M`, `D` do not overlap each other.
2. **Gap rule** — `max(V) + 1 < min(M)` and `max(M) + 1 < min(D)`.
3. **MetalLB size** — `|M| >= 32`.

Any violation aborts with exit `10` before writing.

## Execution

```bash
# Preview without writing:
./scripts/render.sh --cluster <name> --dry-run

# Render (refuses to clobber existing files):
./scripts/render.sh --cluster <name>

# Overwrite existing output:
./scripts/render.sh --cluster <name> --force

# Render from the reference templates shipped with this skill:
./scripts/render.sh --cluster <name> --templates skills/cluster-manifest-render/templates
```

## Outputs

```
clusters/<name>/
├── cluster.yaml
├── control-plane.yaml
├── metallb.yaml
├── workers.yaml
└── values.env          # untouched
```

## Failure modes

| Exit | Meaning |
|---|---|
| 10 | IP invariant violation (overlap, gap, or MetalLB pool < 32). |
| 11 | Missing/empty value in `values.env`, or a template file is absent. |
| 12 | A rendered file failed to parse as YAML, or a placeholder was left unresolved. |
| 13 | Output file exists and `--force` not given. |
| 14 | `--cluster` does not match `values.env:cluster_name`. |

## Notes

- Templates use `{{ .key }}` (Go-template style). The renderer is pure
  bash + a small Python regex substitution — no `gomplate`, `envsubst`, or
  Helm dependency.
- Only the keys listed above are substituted; an unknown `{{ .foo }}` is
  reported as exit 12 rather than silently emptied.
- Storage guidance (control plane on local SSD, workers on shared storage) is
  documented inline in the template headers — read `templates/*.tmpl.yaml`.

## Assets in this skill directory

- `scripts/render.sh` — the renderer.
- `templates/*.tmpl.yaml` — reference Cluster API + CAPMOX templates.
- `tests/run-tests.sh` + `tests/fixtures/example.env` — self-contained
  invariant/render tests (render against the shipped templates in a scratch dir).
- `README.md` — values.env contract, template walkthrough, troubleshooting.
