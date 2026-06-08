# kustomize

A scriptable wrapper around kustomize for the overlay workflow this repo's
Kubernetes addons and manifests follow: **build → validate → diff → apply**,
with the cluster-touching verbs guarded and a working example you can render
right away.

## Why a wrapper (vs raw kustomize/kubectl)

- **One entry point, two builders.** `kz.sh` prefers standalone `kustomize`
  and transparently falls back to `kubectl kustomize`, so the same commands
  work whether or not the standalone binary is installed.
- **The steps around build.** Rendering is rarely the whole job — you validate,
  diff, then apply. Those are bundled, with `apply` gated behind `--yes`.
- **A real example to start from.** `examples/` is a normal base + overlays
  layout you can copy for actual addon overlays.

## Files

```
kustomize/
├── SKILL.md                       # agent-facing: when to invoke, command table
├── README.md                      # this file
├── scripts/
│   └── kz.sh                      # CLI dispatcher (build/validate/diff/apply/list)
├── examples/
│   ├── base/                      # Namespace + Deployment + kustomization.yaml
│   └── overlays/
│       ├── dev/                   # namePrefix dev-, replicas 1
│       └── prod/                  # namePrefix prod-, replicas 3
└── tests/
    ├── run-tests.sh               # builds the examples (real builder or stub)
    └── fixtures/
        └── fake-kustomize.sh      # canned build output when no builder present
```

## Configuration

| Variable | Required | Purpose |
|---|---|---|
| `KUSTOMIZE_BIN` | no | kustomize binary; default `kustomize`. Falls back to `kubectl kustomize`. |
| `KUBECTL_BIN` | no | kubectl binary used for diff/apply and the build fallback. |
| `KUBECONFIG` | for diff/apply | Path to the kubeconfig (standard kubectl behaviour). |
| `KCONTEXT` | no | Context name for diff/apply. |

> `build`, `validate`, and `list` never touch a cluster. Only `diff` and
> `apply` read `KUBECONFIG`. As always, pull the kubeconfig from your secret
> store at runtime — never commit it.

## Command reference

```bash
KZ=./skills/kustomize/scripts/kz.sh
EX=./skills/kustomize/examples

$KZ list "$EX"                       # discover base/overlays under a root
$KZ build "$EX/overlays/dev"         # render to stdout
$KZ validate "$EX/overlays/prod"     # render + offline structural check
$KZ diff "$EX/overlays/dev"          # render + kubectl diff
$KZ apply "$EX/overlays/dev" --yes   # render + kubectl apply (guarded)
```

## The example overlay set

`examples/base` defines a `cluster-addons` Namespace and a tiny `sample-addon`
Deployment (using `registry.k8s.io/pause` so it actually schedules). The two
overlays demonstrate the common pattern:

- `overlays/dev` — `namePrefix: dev-`, replicas patched to 1.
- `overlays/prod` — `namePrefix: prod-`, replicas patched to 3.

Render either and you'll see the prefix and replica count applied. Use it as a
template for real addon overlays (CNI config, MetalLB pools, monitoring, etc.).

## Testing

```bash
./skills/kustomize/tests/run-tests.sh
```

The tests build the bundled examples with a real builder when one is present
(`kustomize`, else `kubectl kustomize`) and a canned stub otherwise, then check
the prefix/patch are applied, that bad input is rejected, that `validate`
passes, that `list` finds the base and both overlays, and that `apply` refuses
without `--yes`.

## Troubleshooting

| Symptom | Likely cause / fix |
|---|---|
| `neither kustomize nor kubectl found on PATH` | Install `kustomize` or a recent `kubectl`. |
| `no kustomization file in: <dir>` | Point at the overlay dir (the one with `kustomization.yaml`), not its parent. |
| `diff`/`apply` hang or error on connection | `KUBECONFIG` unset or the API server is unreachable. |
| `error: accumulating resources … not found` | An overlay `resources:` path is wrong (relative to the overlay dir). |

## Roadmap

- `build --output <dir>` to write rendered manifests for GitOps commit instead
  of stdout.
- An optional `kubeconform`/`kubectl --dry-run=server` validate mode for schema
  checks against real CRDs (CAPI, MetalLB) when a cluster is reachable.
