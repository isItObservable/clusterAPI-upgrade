# kubectl

A small, scriptable wrapper over `kubectl` for the cluster-state questions and
node-lifecycle actions this repo's Cluster API / CAPMOX workflow leans on. It
does not try to replace `kubectl`; it bundles the multi-step queries and the
guarded mutations that come up again and again, so they stay consistent and
hard to get wrong.

## Why a wrapper (vs raw `kubectl`)

- **Composite answers in one call.** "Are all nodes Ready", "is every CAPI
  object healthy", and "block until the cluster settles" are each several flags
  and a parse — bundled here as `nodes`, `capi-health`, and `wait-nodes`.
- **Safe defaults for risky verbs.** `drain` carries `--ignore-daemonsets
  --delete-emptydir-data` and refuses to run without `--yes`; `delete` is not
  wrapped at all.
- **Consistent with the runbook.** The cordon → drain → uncordon dance the
  disk-move runbook describes is exactly these three subcommands.

## Files

```
kubectl/
├── SKILL.md                  # agent-facing: when to invoke, command table
├── README.md                 # this file
├── scripts/
│   └── kctl.sh               # CLI dispatcher (one subcommand per task)
└── tests/
    ├── run-tests.sh          # fixture tests; no live cluster
    └── fixtures/
        └── fake-kubectl.sh   # stub kubectl that serves canned output
```

## Configuration

All configuration is environment variables — nothing is hard-coded:

| Variable | Required | Purpose |
|---|---|---|
| `KUBECONFIG` | yes | Path to the kubeconfig. Honoured natively by kubectl. |
| `KCONTEXT` | no | Context name; adds `--context`. |
| `KNS` | no | Default namespace for namespaced calls. |
| `KUBECTL_BIN` | no | Override the `kubectl` binary (tests point this at a stub). |

> **Never commit a kubeconfig.** It carries cluster endpoints and client
> credentials. Pull it from your secret store / `clusterctl get kubeconfig` at
> runtime and point `KUBECONFIG` at it. This skill reads it and writes nothing.

## Command reference

See the table in [`SKILL.md`](./SKILL.md#commands). Quick tour:

```bash
CLI=./skills/kubectl/scripts/kctl.sh

$CLI contexts                      # kubeconfig contexts
$CLI nodes                         # name  Ready  version
$CLI wait-nodes 600                # block until all Ready (exit 3 on timeout)
$CLI capi-clusters                 # CAPI Cluster objects, all namespaces
$CLI machines demo                 # Machines for cluster "demo"
$CLI capi-health                   # Ready of Cluster/KCP/MD (exit 3 if any not Ready)
$CLI cordon worker-2               # mark unschedulable
$CLI drain worker-2 --yes          # evict workloads (guarded by --yes)
$CLI uncordon worker-2             # mark schedulable
```

## How it maps to the disk-move runbook

The CP disk-move runbook brackets the VM shutdown with a cordon/drain and a
post-boot uncordon, then checks the controllers recover:

1. `kctl.sh cordon <cp-node>` — stop new scheduling.
2. `kctl.sh drain <cp-node> --yes` — evict non-DaemonSet pods.
3. … move the disk, boot the VM …
4. `kctl.sh uncordon <cp-node>` — allow scheduling again.
5. `kctl.sh capi-health` — exits non-zero until every CAPI object is `Ready`.

## Testing

```bash
./skills/kubectl/tests/run-tests.sh
```

`KUBECTL_BIN` is pointed at `tests/fixtures/fake-kubectl.sh`, which routes each
invocation to canned output. The tests exercise the node-Ready parse, the
`wait-nodes` success and timeout paths, the `capi-health` exit-3 gate, and the
`drain` `--yes` guard — all with no live cluster and no kubeconfig, so they are
CI-safe.

## Troubleshooting

| Symptom | Likely cause / fix |
|---|---|
| `The connection to the server … was refused` | `KUBECONFIG` unset or points at an unreachable API server. |
| `error: no context exists with the name` | `KCONTEXT` typo — list with `kctl.sh contexts`. |
| `capi-health needs jq on PATH` | Install `jq`; the health roll-up parses JSON with it. |
| `refusing to drain … without --yes` | Re-run `drain <node> --yes` once you've confirmed it's safe. |
| `the server doesn't have a resource type "clusters.cluster.x-k8s.io"` | You're pointed at a workload cluster, not the management cluster where CAPI objects live. |

## Roadmap

- `kubeconfig <cluster>` helper that shells out to `clusterctl get kubeconfig`
  and writes a 0600 temp file, so workload-cluster calls don't need a manual
  fetch first.
- `rollout-status <kcp|md> <name>` that wraps the CAPI rollout conditions with
  a timeout, mirroring `kubectl rollout status` for core workloads.
