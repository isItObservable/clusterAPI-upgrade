---
name: kustomize
description: >
  Render and apply Kubernetes addon/manifest overlays with kustomize for
  Cluster API / CAPMOX clusters. Wraps `kustomize build` (falling back to
  `kubectl kustomize`) plus the steps around it: client-side validation, a
  `diff` against the live cluster, a guarded `apply`, and an overlay
  discovery `list`. Reads `KUBECONFIG`/`KCONTEXT` from the environment for the
  cluster-touching verbs; embeds no endpoints or secrets. Ships a working
  base + dev/prod overlay example. Use when the user says "render the overlay",
  "kustomize build", "diff the overlay against the cluster", "apply the dev
  overlay", or "list overlays".
license: Apache-2.0
---

# kustomize

A scriptable wrapper around kustomize for the overlay workflow this repo's
addons/manifests follow: build an overlay, validate it, diff it against the
cluster, and apply it — with the cluster-touching verbs guarded.

One file does the work, plus a runnable example:

- `scripts/kz.sh` — CLI dispatcher (build / validate / diff / apply / list).
- `examples/` — a real `base` + `overlays/{dev,prod}` you can build immediately.

## When to use

- Render an overlay to inspect the exact YAML before it hits a cluster.
- Validate an overlay offline in CI (renders, then checks every document
  carries an apiVersion + kind) — no cluster required.
- `diff` a rendered overlay against the live cluster before applying.
- Apply an overlay through a single guarded entry point.

## Do NOT use

- For deleting resources or pruning — this skill only builds/validates/applies.
- To store kubeconfigs. `diff`/`apply` read `KUBECONFIG` from the environment.

## Prerequisites

- `kustomize` **or** `kubectl` (v1.27+, which embeds `kubectl kustomize`) on
  `PATH`. `kz.sh` prefers standalone `kustomize` and falls back to
  `kubectl kustomize` automatically.
- For `diff`/`apply`: a kubeconfig. Export `KUBECONFIG` (and optional
  `KCONTEXT`). `build`/`validate`/`list` need no cluster.
- Optional `KUSTOMIZE_BIN` / `KUBECTL_BIN` overrides (the tests stub these).

## Commands

| Command | What it runs | Notes |
| --- | --- | --- |
| `build <overlay-dir>` | `kustomize build` (or `kubectl kustomize`) | fails on empty output |
| `validate <overlay-dir>` | build + offline structural check (every doc has apiVersion + kind) | no cluster needed |
| `diff <overlay-dir>` | build + `kubectl diff -f -` | needs a reachable cluster |
| `apply <overlay-dir> --yes` | build + `kubectl apply -f -` | requires `--yes` |
| `list <root-dir>` | find dirs holding a kustomization file | overlay/base discovery |

## Example

```bash
KZ=./skills/kustomize/scripts/kz.sh
EX=./skills/kustomize/examples

$KZ list "$EX"                       # -> base, overlays/dev, overlays/prod
$KZ build "$EX/overlays/dev"         # dev-sample-addon, replicas 1
$KZ build "$EX/overlays/prod"        # prod-sample-addon, replicas 3
$KZ validate "$EX/overlays/prod"     # client-side dry-run

export KUBECONFIG=/path/to.kubeconfig   # from your secret store, not here
$KZ diff "$EX/overlays/dev"          # against the live cluster
$KZ apply "$EX/overlays/dev" --yes   # guarded apply
```

The `examples/` tree is a normal kustomize layout: a `base` (Namespace +
Deployment) and two overlays that set a `namePrefix` and patch the replica
count. Copy it as a starting point for real addon overlays.

## Testing

`tests/run-tests.sh` builds the bundled example overlays. It prefers a real
builder (`kustomize`, else `kubectl kustomize`) so the rendering is genuinely
exercised; if neither is installed it falls back to a canned stub. It checks
the `namePrefix` is applied, that missing / non-kustomize dirs are rejected,
that `validate` passes, that `list` finds base + both overlays, and that
`apply` refuses without `--yes`.

```bash
./skills/kustomize/tests/run-tests.sh
```

## Assets in this skill directory

- `scripts/kz.sh` — the CLI dispatcher.
- `examples/base` + `examples/overlays/{dev,prod}` — a working overlay set.
- `tests/run-tests.sh` + `tests/fixtures/` — tests (real builder or stub).
- `README.md` — command catalogue and troubleshooting.
