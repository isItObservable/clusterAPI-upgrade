---
name: cluster-manifest-commit
description: Commit one workload cluster's manifests to a conventional feature branch and open a PR, with a scope guard and an auto-merge policy that keeps control-plane changes under human review.
inputs:
  - A dirty working tree scoped to clusters/<name>/
  - git + gh (authenticated, or GITHUB_TOKEN in the environment)
outputs:
  - A capi/<name>/<change> branch pushed to origin
  - A pull request against the base branch
preconditions:
  - Inside the GitOps repo
  - The pending diff is limited to a single cluster directory
---

# cluster-manifest-commit

The "ship it" half of the render→commit workflow. After
`cluster-manifest-render` writes `clusters/<name>/*.yaml`, this skill puts the
change on a predictable branch, writes a structured commit, pushes, and opens a
PR — refusing to proceed if anything outside that one cluster's directory is
dirty, and refusing to auto-merge changes that alter the control plane.

The point is a boring, auditable trail: every cluster change is one branch, one
commit subject shape, one PR, and the same review gate every time.

---

## Conventions

### Branch

```
capi/<cluster>/<change>
```

`<change>` is kebab-case, e.g. `bump-k8s-1.33.3`, `grow-metallb-pool`,
`add-worker-replica`.

### Commit

```
capi(<cluster>): <change>

Scope: clusters/<cluster>/
Source: <optional issue reference>

Co-Authored-By: <optional, via --co-author>
```

### Scope guard

Before staging anything, the skill runs `git status --porcelain` and aborts if
any path outside `clusters/<cluster>/` is modified. Staging is always
`git add clusters/<cluster>/` — never `git add -A`. This is what stops an
unrelated edit (a management-cluster tweak, a policy change, a README fix) from
silently riding along in a cluster PR.

---

## Auto-merge policy

Not every cluster change carries the same blast radius. Changing a MetalLB pool
or a worker replica count is low-risk and self-evident in review; changing the
control plane (`cluster.yaml`, `control-plane.yaml`) can take down API
availability. So:

| Files changed | Auto-merge |
|---|---|
| `values.env`, `workers.yaml`, `metallb.yaml` only | **eligible** (with `--auto-merge`) |
| `cluster.yaml` or `control-plane.yaml` | **never** — review required |

When `--auto-merge` is requested but the change touches a protected file, the
PR is still opened — just without auto-merge — and the PR body records why.

> This skill *expresses* the policy in the PR it opens, but the enforcement
> lives in your repo's branch protection + `CODEOWNERS`. Wire `CODEOWNERS` so
> `clusters/*/cluster.yaml` and `clusters/*/control-plane.yaml` (and any
> `management-cluster/**` / `policies/**` paths) require a reviewer, and the
> auto-merge here can only ever fast-track the safe set.

---

## Prerequisites

- `git` 2.30+
- `gh` authenticated (`gh auth status`), or a `GITHUB_TOKEN` in the environment
  with permission to push and open PRs. Prefer passing the token via the
  environment / `gh` over persisting credentials in `.git/config`.

---

## Usage

```bash
# Always safe to preview first:
./scripts/commit-and-pr.sh --cluster example --change bump-k8s-1.33.3 --dry-run
```

```
[DRY-RUN] branch:       capi/example/bump-k8s-1.33.3
[DRY-RUN] base:         main
[DRY-RUN] staged scope: clusters/example/
[DRY-RUN] auto-merge:   cluster.yaml or control-plane.yaml touched — review required
[DRY-RUN] commit:
  capi(example): bump-k8s-1.33.3
  ...
```

Common invocations:

```bash
# Low-risk, auto-merge eligible:
./scripts/commit-and-pr.sh --cluster example --change grow-metallb-pool --auto-merge

# Control-plane change — review required even with --auto-merge:
./scripts/commit-and-pr.sh --cluster example --change bump-k8s-1.33.3 \
  --issue TICKET-123 --co-author "Your Name <you@example.com>"

# Just commit locally:
./scripts/commit-and-pr.sh --cluster example --change wip --no-push

# Different base branch:
./scripts/commit-and-pr.sh --cluster example --change hotfix --base release-1.33
```

---

## Exit codes

| Exit | Meaning | What to do |
|---|---|---|
| 20 | Out-of-scope dirty files, or nothing to commit | Stash/branch the unrelated changes; commit them separately. |
| 21 | `git push` failed | Check branch protection, rebase if non-fast-forward, retry. |
| 22 | `gh` not authenticated / PR create failed | `gh auth login` or export a valid `GITHUB_TOKEN`. |
| 23 | `--auto-merge` refused by scope rules | Expected for control-plane changes — the PR is open, get a review. |

---

## Roadmap

- Optional `--reviewer`/`--label` passthrough to `gh pr create`.
- Detect and refuse a secret accidentally staged in the cluster directory.
- A `--policy-file` so the protected-path set is configurable per repo rather
  than hard-coded to `cluster.yaml` / `control-plane.yaml`.
