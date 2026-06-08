---
name: clusterctl-bootstrap
description: Initialize a Cluster API management cluster with the Proxmox (CAPMOX) infrastructure provider at pinned versions. Reads provider pins from `management-cluster/providers/*.yaml`, runs `clusterctl init --infrastructure proxmox --ipam in-cluster` against the current kube-context, and snapshots the installed providers. Use when the user asks to bootstrap a management cluster, run `clusterctl init`, install CAPI providers, initialize CAPI, or add a provider to an existing management cluster. Do NOT use to render workload-cluster manifests, to commit manifests, or against a workload cluster.
license: Apache-2.0
---

# clusterctl-bootstrap

Bootstrap the Cluster API (CAPI) management cluster for a Proxmox environment.
This installs the core CAPI controller, the kubeadm bootstrap / control-plane
providers, and the [`cluster-api-provider-proxmox`](https://github.com/ionos-cloud/cluster-api-provider-proxmox)
(CAPMOX) infrastructure provider at versions pinned in-repo.

`clusterctl init` is idempotent and additive: the first call initializes the
management cluster; later calls can add new provider types without touching
already-installed providers.

## When to invoke

- First-time bootstrap of a fresh management cluster.
- Rebuild after a management-cluster wipe.
- Adding or upgrading a provider — edit the pin under
  `management-cluster/providers/` first, then re-run.

## When NOT to invoke

- Rendering workload-cluster manifests — that's `cluster-manifest-render`.
- Committing / PR-ing manifests — that's `cluster-manifest-commit`.
- Against a workload cluster — this targets the **management** cluster only.

## Inputs to gather before executing

- A kubeconfig/context pointing at the **management** cluster.
- Provider pin files present under `management-cluster/providers/`:

  | File | Provider |
  |---|---|
  | `core-capi.yaml` | Core Cluster API |
  | `bootstrap-kubeadm.yaml` | kubeadm bootstrap provider |
  | `control-plane-kubeadm.yaml` | kubeadm control-plane provider |
  | `infrastructure-proxmox.yaml` | CAPMOX infrastructure provider |

  Each file holds a top-level `version:` string, e.g. `version: v0.8.1`.

- Proxmox credentials in the environment (consumed by CAPMOX, not committed):
  `PROXMOX_URL`, `PROXMOX_TOKEN` (`user@realm!tokenid`), `PROXMOX_SECRET`.

## Preconditions to verify

- `clusterctl`, `kubectl`, and `python3` (+ PyYAML) on `PATH`.
- The management cluster's Kubernetes minor is in the supported range
  (`1.31`–`1.35`).
- Working directory is the GitOps repo root (the script resolves it with
  `git rev-parse --show-toplevel`).

## Execution

Preview the exact `clusterctl init` invocation without contacting the cluster
or requiring secrets:

```bash
./scripts/bootstrap.sh --dry-run
```

Run the bootstrap:

```bash
./scripts/bootstrap.sh
```

Target a named context, or reinitialize an already-bootstrapped cluster:

```bash
./scripts/bootstrap.sh --kube-context mgmt
./scripts/bootstrap.sh --force
```

The composed command is:

```bash
clusterctl init \
  --core           cluster-api:<core-version> \
  --bootstrap      kubeadm:<bootstrap-version> \
  --control-plane  kubeadm:<control-plane-version> \
  --infrastructure proxmox:<capmox-version> \
  --ipam in-cluster
```

## What it writes

- `management-cluster/capi-state/providers.yaml` — a snapshot of the installed
  provider versions, written only on a successful `clusterctl init`. Commit
  this for drift detection.

Kubeconfigs and any tarballs under `capi-state/` should be `.gitignore`d.

## Invariants

- The version resolved by `clusterctl init` must equal the in-repo pin.
- `management-cluster/providers/` is read-only input — never modified here.
- The snapshot is written only after a successful init.

## Failure modes

| Exit | Meaning |
|---|---|
| 2 | `clusterctl`, `kubectl`, or `python3`/PyYAML not available. |
| 3 | Provider pin file missing or has no `version` key. |
| 4 | Missing `PROXMOX_URL` / `PROXMOX_TOKEN` / `PROXMOX_SECRET`. |
| 5 | Management cluster K8s version outside `[1.31, 1.35]`. |
| 6 | Cluster already bootstrapped and `--force` not passed. |
| 7 | `clusterctl init` failed (or a secret leaked into a staged diff). |

## Safety stance

- `PROXMOX_SECRET` is read from the environment only — never echoed, never
  written to `capi-state/`. The script aborts if it detects the secret in a
  staged diff.
- Refuses to reinitialize an already-bootstrapped cluster unless `--force` is
  explicit.
- `--dry-run` requires no secrets, so the plan can be reviewed safely.

## Assets in this skill directory

- `scripts/bootstrap.sh` — the bootstrap entry point.
- `README.md` — human-readable walkthrough, provider-pin layout, and the
  additive `clusterctl init` model.
