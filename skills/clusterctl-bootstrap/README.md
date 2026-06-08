---
name: clusterctl-bootstrap
description: Initialize a Cluster API management cluster with the Proxmox (CAPMOX) infrastructure provider at pinned versions, then snapshot the installed providers for drift detection.
inputs:
  - A kubeconfig/context for the management cluster
  - Provider pin files under management-cluster/providers/*.yaml
  - Proxmox API credentials in the environment (PROXMOX_URL / PROXMOX_TOKEN / PROXMOX_SECRET)
outputs:
  - Core CAPI + kubeadm bootstrap/control-plane + CAPMOX providers installed on the cluster
  - management-cluster/capi-state/providers.yaml snapshot (commit this)
preconditions:
  - clusterctl, kubectl, python3 (+PyYAML) on PATH
  - Management cluster Kubernetes minor in [1.31, 1.35]
---

# clusterctl-bootstrap

Stand up the Cluster API control plane on a management cluster, with the
[`cluster-api-provider-proxmox`](https://github.com/ionos-cloud/cluster-api-provider-proxmox)
(CAPMOX) infrastructure provider and in-cluster IPAM, at versions you pin in
your GitOps repo. After bootstrap, this cluster is what reconciles your
Proxmox-backed workload clusters.

This is the supported, reproducible alternative to running `clusterctl init`
by hand and hoping the versions line up: the pins live in git, the command is
derived from them, and the result is snapshotted back into the repo.

---

## Why pin providers in-repo

`clusterctl init` will happily install whatever is "latest" for each provider.
On a long-lived management cluster that is how you end up with a CAPMOX version
that no longer matches the manifests you render, or a core/CAPMOX contract skew
that only shows up when a machine fails to provision.

Keeping a `version:` per provider under `management-cluster/providers/` makes
the bootstrap deterministic and reviewable. Upgrades become a one-line PR to a
pin file, followed by a re-run.

```
management-cluster/
├── providers/
│   ├── core-capi.yaml              # version: v1.x.y
│   ├── bootstrap-kubeadm.yaml      # version: v1.x.y
│   ├── control-plane-kubeadm.yaml  # version: v1.x.y
│   └── infrastructure-proxmox.yaml # version: v0.8.1   (CAPMOX)
└── capi-state/
    └── providers.yaml              # written by this skill (commit it)
```

Each pin file is minimal:

```yaml
# management-cluster/providers/infrastructure-proxmox.yaml
version: v0.8.1
```

---

## The additive `clusterctl init` model

Per the upstream [CAPI book](https://cluster-api.sigs.k8s.io/clusterctl/commands/init),
the first `clusterctl init` initializes the management cluster, and subsequent
calls add more providers. `init` is idempotent — it will not touch providers
that are already installed.

So the flow is:

1. **Bootstrap once** with the four core pins (core, bootstrap, control-plane,
   infrastructure-proxmox).
2. **Later**, to add another provider type, drop in its pin file and re-run.
   Existing providers are left alone.

This skill always passes `--ipam in-cluster` so CAPMOX can assign node
addresses from a pool you define in your workload manifests (see
`cluster-manifest-render`).

---

## Prerequisites

### Tooling

- `clusterctl` (matching the core CAPI minor you're pinning)
- `kubectl` with a context for the **management** cluster
- `python3` with `PyYAML` (`python3 -c 'import yaml'`) — parses the pin files

### Credentials

CAPMOX needs to reach the Proxmox API. Provide these in the environment; they
are consumed by the provider and are **never** written to the repo:

```bash
export PROXMOX_URL="https://<proxmox-host>:8006/api2/json"
export PROXMOX_TOKEN="user@pve!tokenid"
export PROXMOX_SECRET="<token-secret-uuid>"
```

Scope the token to a role, not root. Keep the secret out of git — `.gitignore`
the kubeconfigs and any state tarballs under `capi-state/`.

---

## Usage

Always dry-run first to see exactly what will be installed:

```bash
./scripts/bootstrap.sh --dry-run
```

```
[DRY-RUN] would execute:
  clusterctl init --core cluster-api:v1.x.y --bootstrap kubeadm:v1.x.y \
    --control-plane kubeadm:v1.x.y --infrastructure proxmox:v0.8.1 --ipam in-cluster
[DRY-RUN] pinned versions:
  core-capi:              v1.x.y
  bootstrap-kubeadm:      v1.x.y
  control-plane-kubeadm:  v1.x.y
  infrastructure-proxmox: v0.8.1
```

Then run it:

```bash
./scripts/bootstrap.sh
```

Options:

| Flag | Effect |
|---|---|
| `--dry-run` | Print the planned command + pins; contact nothing; no secrets needed. |
| `--force` | Reinitialize even if `cluster-api-system` already exists. |
| `--kubeconfig <path>` | Use a specific kubeconfig. |
| `--kube-context <name>` | Use a specific context. |

After a successful run, commit the snapshot:

```bash
git add management-cluster/capi-state/providers.yaml
git commit -m "chore(capi): snapshot installed providers after bootstrap"
```

---

## Validating the result

```bash
kubectl get pods -n capi-system
kubectl get pods -n capi-kubeadm-bootstrap-system
kubectl get pods -n capi-kubeadm-control-plane-system
kubectl get pods -n capmox-system          # CAPMOX controller
clusterctl version --output yaml            # compare against your pins
```

All controller pods should reach `Running`. The reported provider versions
must match `management-cluster/providers/*.yaml`.

---

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| Exit 3, "no 'version' key" | Pin file empty or wrong shape | Ensure each pin has a top-level `version: vX.Y.Z`. |
| Exit 5, version out of range | Management cluster too old/new | Use a management cluster on K8s 1.31–1.35, or adjust the gate in `scripts/bootstrap.sh`. |
| Exit 6, already bootstrapped | `cluster-api-system` exists | Intended guard. Re-run with `--force` only if you really want to reinit. |
| CAPMOX pods `CrashLoopBackOff` | Bad/empty Proxmox credentials | Re-check `PROXMOX_URL/TOKEN/SECRET`; confirm the token can reach the API. |
| `clusterctl init` can't pull a provider | Version yanked or typo'd | Verify the pinned version exists upstream for that provider. |

---

## Roadmap

- Optional `--addon <name>` passthrough for additive provider installs.
- Verify the snapshot against the pins on every run and warn on drift.
- Emit a CAPMOX `ProxmoxCluster`/credentials `Secret` scaffold after bootstrap.
