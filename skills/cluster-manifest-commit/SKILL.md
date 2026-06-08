---
name: cluster-manifest-commit
description: Commit one workload cluster's rendered manifests onto a conventional feature branch (`capi/<cluster>/<change>`), push, and open a pull request, enforcing a scope guard (only that cluster's directory may be dirty) and an auto-merge policy (values/workers/metallb may auto-merge; cluster.yaml and control-plane.yaml require review). Use when the user asks to commit a cluster change, open a cluster PR, ship a manifest, or push a cluster branch. Never pushes to the base branch directly. Do NOT use to render manifests (that's cluster-manifest-render).
license: Apache-2.0
---

# cluster-manifest-commit

Take the pending manifest changes for a single workload cluster, put them on a
conventional feature branch, push, and open a PR — with a scope guard so a
stray edit elsewhere in the repo can't ride along, and an auto-merge policy so
low-risk changes flow while control-plane changes always get a human review.

## When to invoke

- After `cluster-manifest-render` (or a hand edit) under `clusters/<cluster>/`.
- Only when the pending diff is scoped to **one** cluster directory.

## When NOT to invoke

- To render manifests — that's `cluster-manifest-render`.
- When the working tree has unrelated dirty files (the scope guard will refuse).
- To merge the PR itself — that's governed by branch protection / reviewers.

## Conventions enforced

- **Branch:** `capi/<cluster>/<change>` where `<change>` is kebab-case.
- **Commit subject:** `capi(<cluster>): <change>`.
- **Scope guard:** before staging, `git status --porcelain` must show changes
  only under `clusters/<cluster>/`. Anything else aborts (exit 20). Staging is
  `git add clusters/<cluster>/` — never `git add -A`.

## Auto-merge policy

Auto-merge is **eligible** only when the diff is limited to:

- `clusters/<cluster>/values.env`
- `clusters/<cluster>/workers.yaml`
- `clusters/<cluster>/metallb.yaml`

Auto-merge is **refused** (review required) when the diff touches:

- `clusters/<cluster>/cluster.yaml`
- `clusters/<cluster>/control-plane.yaml`

If `--auto-merge` is requested but the scope makes it ineligible, the PR is
still opened — just without auto-merge — and a note is added to the PR body.

## Execution

```bash
# Preview the branch, commit, and PR body without touching git:
./scripts/commit-and-pr.sh --cluster <name> --change <slug> --dry-run

# Ship a values-only change with auto-merge:
./scripts/commit-and-pr.sh --cluster <name> --change bump-metallb-pool --auto-merge

# Ship a control-plane change (review required regardless of --auto-merge):
./scripts/commit-and-pr.sh --cluster <name> --change bump-k8s-1.33.3 \
  --co-author "Your Name <you@example.com>"

# Commit locally only:
./scripts/commit-and-pr.sh --cluster <name> --change wip --no-push
```

| Flag | Effect |
|---|---|
| `--cluster <name>` | (Required) target cluster under `clusters/`. |
| `--change <slug>` | (Required) kebab-case change summary. |
| `--message <text>` | Commit body. Defaults to a generated scope summary. |
| `--issue <id>` | Reference embedded in the commit + PR body. |
| `--co-author "Name <email>"` | Adds a `Co-Authored-By` trailer. |
| `--base <branch>` | PR base branch (default `main`). |
| `--auto-merge` | Request auto-merge (honored only if scope allows). |
| `--no-push` | Commit locally, skip push + PR. |
| `--dry-run` | Print the plan; touch no git state. |

## Prerequisites

- `git` 2.30+ and `gh` (authenticated, or `GITHUB_TOKEN` in the environment).
- Working directory inside the GitOps repo.

## Failure modes

| Exit | Meaning |
|---|---|
| 20 | Dirty files outside the cluster scope, or nothing to commit. |
| 21 | `git push` failed (branch protection, non-fast-forward, or network). |
| 22 | `gh` not authenticated, or `gh pr create` failed. |
| 23 | `--auto-merge` requested but scope rules refused it (PR still opened; non-zero is a warning). |

## Safety stance

- **Never pushes to the base branch.** Always a `capi/<cluster>/<change>` branch + PR.
- **Scoped staging only.** Refuses to commit when files outside the cluster
  directory are dirty, so a management-cluster or policy edit can't sneak into
  a cluster PR.
- **Control-plane changes always get review.** `cluster.yaml` /
  `control-plane.yaml` are never auto-merged.

## Assets in this skill directory

- `scripts/commit-and-pr.sh` — branch + commit + push + PR entry point.
- `README.md` — the branch/commit conventions, auto-merge rationale, and how
  to wire the policy to branch protection / CODEOWNERS.
