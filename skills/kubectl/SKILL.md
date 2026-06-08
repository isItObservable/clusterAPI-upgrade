---
name: kubectl
description: >
  Inspect and operate Cluster API / CAPMOX clusters with `kubectl` from the
  management cluster's kubeconfig. Wraps the read calls an operator actually
  makes — node readiness, CAPI `Cluster`/`Machine`/`KubeadmControlPlane`/
  `MachineDeployment` health, rollout/condition status — plus guarded
  node-lifecycle actions (cordon / drain / uncordon) used during VM moves and
  maintenance. Reads `KUBECONFIG` (and optional `KCONTEXT`/`KNS`) from the
  environment; never embeds cluster endpoints or tokens. Use when the user says
  "check node readiness", "are the CAPI machines healthy", "cordon/drain a
  node", "wait for nodes Ready", or "show cluster-api status".
license: Apache-2.0
---

# kubectl

A thin, scriptable wrapper over `kubectl` for the cluster-state questions and
node-lifecycle actions this repo's Cluster API / CAPMOX workflow depends on.
It is **not** a `kubectl` replacement — it bundles the handful of multi-step
queries and guarded mutations that come up repeatedly, so they are consistent
and safe.

One file does the work:

- `scripts/kctl.sh` — a CLI dispatcher; one subcommand per task.

## When to use

- Read-only cluster visibility: node readiness, CAPI object health, rollout
  status of a `KubeadmControlPlane` or `MachineDeployment`.
- The node-prep steps in the CP disk-move runbook: `cordon` then `drain`
  before shutting a node's VM, `uncordon` after it boots clean.
- A scriptable `wait-nodes` gate that blocks until every node is `Ready` (or a
  timeout), so provisioning steps don't race ahead of the kubelet.

## Do NOT use

- For `delete` of CAPI objects or namespaces — destructive cluster surgery
  stays a deliberate, manual `kubectl`/`clusterctl` step.
- To store kubeconfigs or tokens. The skill reads `KUBECONFIG` from the
  environment at call time and writes nothing.

## Prerequisites

- `kubectl` (v1.27+) on `PATH`. `jq` is optional — only the `capi-health`
  JSON path uses it.
- A kubeconfig for the **management** cluster (CAPI objects live there) and/or
  a workload cluster. Export:
  - `KUBECONFIG` — path to the kubeconfig (standard kubectl behaviour).
  - `KCONTEXT` — optional context name; adds `--context`.
  - `KNS` — optional default namespace for namespaced calls.
- Optional `KUBECTL_BIN` to override the `kubectl` binary (the tests stub it).

## Commands

| Command | What it runs | Output |
| --- | --- | --- |
| `contexts` | `config get-contexts -o name` | one context per line |
| `nodes` | `get nodes` + per-node Ready condition | `<node>\t<Ready>\t<version>` |
| `wait-nodes [timeout]` | poll `get nodes` until all `Ready` | exit 0 when all Ready, exit 3 on timeout |
| `capi-clusters` | `get clusters.cluster.x-k8s.io -A` | name / phase / age |
| `machines [cluster]` | `get machines.cluster.x-k8s.io -A` | machine / cluster / phase / node |
| `capi-health` | conditions of Cluster/KCP/MD | `<kind>/<name>\t<Ready>\t<reason>`; exit 3 if any not Ready |
| `cordon <node>` | `cordon <node>` | kubectl output |
| `drain <node>` | `drain` (ignore-daemonsets, delete-emptydir) | kubectl output |
| `uncordon <node>` | `uncordon <node>` | kubectl output |

`drain` requires `--yes` to proceed (it evicts workloads); without it the
command prints what it would do and exits non-zero.

## How it maps to the disk-move runbook

The CP disk-move runbook (AGENTS.md) brackets the VM shutdown with:

> `kubectl cordon <cp-node>` and drain non-DS pods … later `kubectl uncordon
> <cp-node>` and confirm controllers stop crashlooping.

`cordon` / `drain --yes` / `uncordon` are those exact steps with the standard
flags baked in, and `capi-health` is the post-move "are the controllers happy"
check, scripted to exit non-zero if any CAPI object is still not `Ready`.

## Examples

```bash
export KUBECONFIG=/path/to/mgmt.kubeconfig      # from your secret store, not here
export KCONTEXT=mgmt-admin@mgmt                  # optional

./skills/kubectl/scripts/kctl.sh nodes
./skills/kubectl/scripts/kctl.sh wait-nodes 600
./skills/kubectl/scripts/kctl.sh capi-health
./skills/kubectl/scripts/kctl.sh cordon worker-2
./skills/kubectl/scripts/kctl.sh drain worker-2 --yes
```

## Testing

`tests/run-tests.sh` points `KUBECTL_BIN` at `tests/fixtures/fake-kubectl.sh`,
a stub that serves canned output, so the dispatcher logic (the node-Ready
parse, the `wait-nodes` loop, the `capi-health` exit-3 gate, and the `drain`
confirmation guard) is exercised with no live cluster and no kubeconfig.

```bash
./skills/kubectl/tests/run-tests.sh
```

## Security notes

- The kubeconfig path is read from `KUBECONFIG` at call time; nothing is
  persisted or printed.
- Destructive verbs (`delete`) are intentionally not wrapped; `drain` is gated
  behind an explicit `--yes`.

## Assets in this skill directory

- `scripts/kctl.sh` — the CLI dispatcher.
- `tests/run-tests.sh` + `tests/fixtures/` — fixture-based tests (no cluster).
- `README.md` — command catalogue and troubleshooting.
