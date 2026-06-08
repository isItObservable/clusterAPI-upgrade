#!/usr/bin/env bash
# clusterctl-bootstrap: initialize a Cluster API management cluster with the
# Proxmox (CAPMOX) infrastructure provider at pinned versions.
# See SKILL.md for the full spec. Exit codes match SKILL.md "Failure modes".

set -euo pipefail

DRY_RUN=0
FORCE=0
KUBECONFIG_ARG=""
KUBE_CONTEXT_ARG=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run) DRY_RUN=1 ;;
        --force) FORCE=1 ;;
        --kubeconfig) KUBECONFIG_ARG="$2"; shift ;;
        --kube-context) KUBE_CONTEXT_ARG="$2"; shift ;;
        -h|--help)
            sed -n '2,4p' "$0"
            echo "Usage: $0 [--dry-run] [--force] [--kubeconfig PATH] [--kube-context NAME]"
            exit 0
            ;;
        *) echo "unknown arg: $1" >&2; exit 1 ;;
    esac
    shift
done

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
PROVIDERS_DIR="$REPO_ROOT/management-cluster/providers"
STATE_DIR="$REPO_ROOT/management-cluster/capi-state"

log() { printf '[clusterctl-bootstrap] %s\n' "$*" >&2; }
die() { local code="$1"; shift; log "FATAL (exit $code): $*"; exit "$code"; }

# Step 1 — tool checks
for tool in clusterctl kubectl python3; do
    command -v "$tool" >/dev/null 2>&1 || die 2 "'$tool' not on PATH"
done
python3 -c 'import yaml' 2>/dev/null || die 2 "python3 missing PyYAML (pip install pyyaml)"

# Step 2 — env checks (skipped under --dry-run so the plan can be inspected
# without secrets present)
if [[ "$DRY_RUN" -eq 0 ]]; then
    : "${PROXMOX_URL:?PROXMOX_URL is required}" || die 4 "PROXMOX_URL unset"
    : "${PROXMOX_TOKEN:?PROXMOX_TOKEN is required}" || die 4 "PROXMOX_TOKEN unset"
    : "${PROXMOX_SECRET:?PROXMOX_SECRET is required}" || die 4 "PROXMOX_SECRET unset"
fi

KUBE_ARGS=()
[[ -n "$KUBECONFIG_ARG" ]] && KUBE_ARGS+=(--kubeconfig "$KUBECONFIG_ARG")
[[ -n "$KUBE_CONTEXT_ARG" ]] && KUBE_ARGS+=(--context "$KUBE_CONTEXT_ARG")

# Step 3 — K8s version gate (skipped under --dry-run)
if [[ "$DRY_RUN" -eq 0 ]]; then
    SERVER_VERSION=$(kubectl "${KUBE_ARGS[@]}" version -o json 2>/dev/null | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("serverVersion",{}).get("gitVersion",""))' || true)
    [[ -n "$SERVER_VERSION" ]] || die 5 "could not read server version from kubectl"
    MINOR=$(echo "$SERVER_VERSION" | sed -E 's/^v?1\.([0-9]+).*/\1/')
    if ! [[ "$MINOR" =~ ^[0-9]+$ ]] || (( MINOR < 31 || MINOR > 35 )); then
        die 5 "mgmt K8s version $SERVER_VERSION outside supported range [1.31, 1.35]"
    fi
fi

# Step 4 — parse pinned versions
read_pin() {
    local file="$1"
    [[ -f "$file" ]] || die 3 "missing provider pin file: $file"
    local v
    v=$(python3 -c "
import yaml, sys
d = yaml.safe_load(open(sys.argv[1])) or {}
print(d.get('version') or '')
" "$file")
    [[ -n "$v" ]] || die 3 "no 'version' key in $file"
    echo "$v"
}

CORE_VERSION=$(read_pin "$PROVIDERS_DIR/core-capi.yaml")
BOOTSTRAP_VERSION=$(read_pin "$PROVIDERS_DIR/bootstrap-kubeadm.yaml")
CONTROL_PLANE_VERSION=$(read_pin "$PROVIDERS_DIR/control-plane-kubeadm.yaml")
CAPMOX_VERSION=$(read_pin "$PROVIDERS_DIR/infrastructure-proxmox.yaml")

# Step 5 — already-bootstrapped check (skipped under --dry-run)
if [[ "$DRY_RUN" -eq 0 && "$FORCE" -eq 0 ]]; then
    if kubectl "${KUBE_ARGS[@]}" get namespace cluster-api-system >/dev/null 2>&1; then
        die 6 "mgmt cluster already has cluster-api-system namespace. Re-run with --force to reinit."
    fi
fi

# Step 6 — compose and run / print clusterctl init
CMD=(clusterctl "${KUBE_ARGS[@]}" init
    --core "cluster-api:${CORE_VERSION}"
    --bootstrap "kubeadm:${BOOTSTRAP_VERSION}"
    --control-plane "kubeadm:${CONTROL_PLANE_VERSION}"
    --infrastructure "proxmox:${CAPMOX_VERSION}"
    --ipam in-cluster
)

if [[ "$DRY_RUN" -eq 1 ]]; then
    printf '[DRY-RUN] would execute:\n'
    printf '  '; printf '%q ' "${CMD[@]}"; printf '\n'
    printf '[DRY-RUN] pinned versions:\n'
    printf '  core-capi:              %s\n' "$CORE_VERSION"
    printf '  bootstrap-kubeadm:      %s\n' "$BOOTSTRAP_VERSION"
    printf '  control-plane-kubeadm:  %s\n' "$CONTROL_PLANE_VERSION"
    printf '  infrastructure-proxmox: %s\n' "$CAPMOX_VERSION"
    exit 0
fi

log "running clusterctl init (core=$CORE_VERSION capmox=$CAPMOX_VERSION)"
"${CMD[@]}" || die 7 "clusterctl init failed"

# Step 7 — snapshot installed providers for audit / drift detection
mkdir -p "$STATE_DIR"
SNAPSHOT="$STATE_DIR/providers.yaml"
{
    echo "# Snapshot written by clusterctl-bootstrap on $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "# Source pins: management-cluster/providers/"
    clusterctl "${KUBE_ARGS[@]}" version --output yaml
} > "$SNAPSHOT"

# Defensive: the Proxmox token secret must never appear in anything staged.
if [[ "$DRY_RUN" -eq 0 ]] && git -C "$REPO_ROOT" rev-parse >/dev/null 2>&1; then
    if git -C "$REPO_ROOT" diff --cached 2>/dev/null | grep -q -F "${PROXMOX_SECRET:-__never__}"; then
        die 7 "PROXMOX_SECRET detected in staged diff — aborting before any commit happens"
    fi
fi

log "bootstrap complete, snapshot at $SNAPSHOT"
