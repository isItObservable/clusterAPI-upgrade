#!/usr/bin/env bash
# cluster-manifest-commit: branch + commit + push + open a PR for one workload
# cluster's manifests, enforcing a scope guard and an auto-merge policy.
# See SKILL.md for the policy and exit codes.

set -euo pipefail

CLUSTER=""
CHANGE=""
MESSAGE=""
ISSUE=""
CO_AUTHOR=""
BASE="main"
AUTO_MERGE=0
NO_PUSH=0
DRY_RUN=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --cluster) CLUSTER="$2"; shift ;;
        --change) CHANGE="$2"; shift ;;
        --message) MESSAGE="$2"; shift ;;
        --issue) ISSUE="$2"; shift ;;
        --co-author) CO_AUTHOR="$2"; shift ;;
        --base) BASE="$2"; shift ;;
        --auto-merge) AUTO_MERGE=1 ;;
        --no-push) NO_PUSH=1 ;;
        --dry-run) DRY_RUN=1 ;;
        -h|--help)
            echo "Usage: $0 --cluster NAME --change SLUG [--message TEXT] [--issue ID]"
            echo "          [--co-author 'Name <email>'] [--base BRANCH] [--auto-merge] [--no-push] [--dry-run]"
            exit 0
            ;;
        *) echo "unknown arg: $1" >&2; exit 1 ;;
    esac
    shift
done

[[ -n "$CLUSTER" && -n "$CHANGE" ]] || { echo "--cluster and --change are required" >&2; exit 1; }
[[ "$CHANGE" =~ ^[a-z0-9]+(-[a-z0-9.]+)*$ ]] || { echo "--change must be kebab-case" >&2; exit 1; }

command -v git >/dev/null 2>&1 || { echo "git not on PATH" >&2; exit 2; }
command -v gh >/dev/null 2>&1 || { echo "gh not on PATH" >&2; exit 2; }

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "not inside a git repo" >&2; exit 2; }
cd "$REPO_ROOT"

log() { printf '[cluster-manifest-commit] %s\n' "$*" >&2; }
die() { local code="$1"; shift; log "FATAL (exit $code): $*"; exit "$code"; }

BRANCH="capi/$CLUSTER/$CHANGE"

# --- Scope guard ---
# Only this cluster's directory may be dirty. Within it, cluster.yaml and
# control-plane.yaml are "review required" (they change the control plane);
# values.env / workers.yaml / metallb.yaml are auto-merge eligible.
SCOPE_PREFIX="clusters/$CLUSTER/"
PROTECTED=(
    "clusters/$CLUSTER/cluster.yaml"
    "clusters/$CLUSTER/control-plane.yaml"
)

STATUS=$(git status --porcelain --untracked-files=all)

if [[ -z "$STATUS" && "$DRY_RUN" -eq 0 ]]; then
    die 20 "no changes staged or unstaged — nothing to commit"
fi

OUT_OF_SCOPE=0
REVIEW_REQUIRED=0

while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    path="${line:3}"
    # Handle "src -> dst" (renames)
    if [[ "$path" == *" -> "* ]]; then
        path="${path##* -> }"
    fi
    case "$path" in
        "$SCOPE_PREFIX"*)
            for p in "${PROTECTED[@]}"; do
                [[ "$path" == "$p" ]] && REVIEW_REQUIRED=1
            done
            ;;
        *)
            OUT_OF_SCOPE=1
            ;;
    esac
done <<<"$STATUS"

if [[ "$OUT_OF_SCOPE" -eq 1 ]]; then
    log "dirty files outside $SCOPE_PREFIX — listing:"
    echo "$STATUS" >&2
    die 20 "refusing to commit: scope guard hit (use a separate branch for non-$CLUSTER changes)"
fi

# --- Auto-merge decision ---
AM_REASON=""
AM_ENABLED=0
if [[ "$REVIEW_REQUIRED" -eq 1 ]]; then
    AM_REASON="cluster.yaml or control-plane.yaml touched — review required"
elif [[ "$AUTO_MERGE" -eq 1 ]]; then
    AM_ENABLED=1
    AM_REASON="scope = values.env/workers.yaml/metallb.yaml only"
else
    AM_REASON="--auto-merge not requested"
fi

# --- Build commit message ---
if [[ -z "$MESSAGE" ]]; then
    MESSAGE="Scope: clusters/$CLUSTER/"
    [[ -n "$ISSUE" ]] && MESSAGE="$MESSAGE"$'\n'"Source: $ISSUE"
fi
COMMIT_BODY="capi($CLUSTER): $CHANGE

$MESSAGE"
[[ -n "$CO_AUTHOR" ]] && COMMIT_BODY="$COMMIT_BODY

Co-Authored-By: $CO_AUTHOR"

# --- PR body ---
PR_AM_LINE="disabled — $AM_REASON"
[[ "$AM_ENABLED" -eq 1 ]] && PR_AM_LINE="enabled — $AM_REASON"
PR_BODY="## Summary
capi($CLUSTER): $CHANGE

## Scope
- clusters/$CLUSTER/

## Invariants confirmed
- [ ] IP non-overlap (VIP / node pool / MetalLB / DHCP)
- [ ] MetalLB pool size >= 32
- [ ] Control-plane storage on per-node local SSD (etcd on boot volume)

## Source
${ISSUE:-_not provided_}

## Auto-merge
$PR_AM_LINE"

if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "[DRY-RUN] branch:       $BRANCH"
    echo "[DRY-RUN] base:         $BASE"
    echo "[DRY-RUN] staged scope: $SCOPE_PREFIX"
    echo "[DRY-RUN] auto-merge:   $AM_REASON"
    echo "[DRY-RUN] commit:"
    echo "$COMMIT_BODY" | sed 's/^/  /'
    echo "[DRY-RUN] pr body:"
    echo "$PR_BODY" | sed 's/^/  /'
    exit 0
fi

# --- Branch ---
CURRENT=$(git rev-parse --abbrev-ref HEAD)
if [[ "$CURRENT" != "$BRANCH" ]]; then
    if git show-ref --verify --quiet "refs/heads/$BRANCH"; then
        git checkout "$BRANCH"
    else
        git checkout -b "$BRANCH"
    fi
fi

# --- Stage + commit (only this cluster's directory) ---
git add "$SCOPE_PREFIX"
if git diff --cached --quiet; then
    die 20 "nothing under $SCOPE_PREFIX was staged"
fi
git commit -m "$COMMIT_BODY"

# --- Push ---
if [[ "$NO_PUSH" -eq 1 ]]; then
    log "committed locally on $BRANCH (--no-push)"
    exit 0
fi

if ! git push -u origin HEAD; then
    die 21 "git push failed (branch protection, non-fast-forward, or network)"
fi

# --- PR ---
if ! gh auth status >/dev/null 2>&1; then
    die 22 "gh not authenticated"
fi

PR_TITLE="capi($CLUSTER): $CHANGE"
PR_URL=$(gh pr create --base "$BASE" --head "$BRANCH" --title "$PR_TITLE" --body "$PR_BODY" 2>&1) || die 22 "gh pr create failed: $PR_URL"
log "PR opened: $PR_URL"

# --- Auto-merge ---
if [[ "$AUTO_MERGE" -eq 1 && "$AM_ENABLED" -eq 1 ]]; then
    if gh pr merge --auto --squash "$PR_URL"; then
        log "auto-merge enabled"
    else
        log "WARN: gh pr merge --auto failed (likely branch protection). PR is open."
    fi
elif [[ "$AUTO_MERGE" -eq 1 && "$AM_ENABLED" -eq 0 ]]; then
    log "WARN: --auto-merge requested but scope rules refused it ($AM_REASON). PR opened without auto-merge."
    exit 23
fi
