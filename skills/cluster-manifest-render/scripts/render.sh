#!/usr/bin/env bash
# cluster-manifest-render: render *.tmpl.yaml templates into a workload
# cluster's manifest set, enforcing the IP-pool invariants before writing.
# See SKILL.md for the invariants and exit codes.

set -euo pipefail

CLUSTER=""
TEMPLATES_ARG=""
DRY_RUN=0
FORCE=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --cluster) CLUSTER="$2"; shift ;;
        --templates) TEMPLATES_ARG="$2"; shift ;;
        --dry-run) DRY_RUN=1 ;;
        --force) FORCE=1 ;;
        -h|--help)
            echo "Usage: $0 --cluster NAME [--templates DIR] [--dry-run] [--force]"
            exit 0
            ;;
        *) echo "unknown arg: $1" >&2; exit 1 ;;
    esac
    shift
done

[[ -n "$CLUSTER" ]] || { echo "--cluster is required" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "python3 not on PATH" >&2; exit 2; }
python3 -c 'import yaml' 2>/dev/null || { echo "python3 missing PyYAML" >&2; exit 2; }

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
TEMPLATE_DIR="${TEMPLATES_ARG:-$REPO_ROOT/_templates}"
CLUSTER_DIR="$REPO_ROOT/clusters/$CLUSTER"
VALUES="$CLUSTER_DIR/values.env"

log() { printf '[cluster-manifest-render] %s\n' "$*" >&2; }
die() { local code="$1"; shift; log "FATAL (exit $code): $*"; exit "$code"; }

[[ -f "$VALUES" ]] || die 11 "values.env not found: $VALUES"

# Load values.env — strictly KEY=VALUE, no eval side effects.
set -a
# shellcheck disable=SC1090
source "$VALUES"
set +a

# Required variable list — single source of truth. Keys are lowercase and
# match the {{ .key }} placeholders in the templates.
REQUIRED=(
    cluster_name k8s_version
    os_image source_node template_id
    cp_replicas cp_cpus cp_memory_mib cp_disk_storage cp_disk_size_gb
    worker_replicas worker_cpus worker_memory_mib worker_disk_storage worker_disk_size_gb
    vip pod_cidr service_cidr
    metallb_pool_start metallb_pool_end
    node_pool_start node_pool_end
    dhcp_reserve_start dhcp_reserve_end
)
for v in "${REQUIRED[@]}"; do
    [[ -n "${!v:-}" ]] || die 11 "$v not set in $VALUES"
done

[[ "$cluster_name" == "$CLUSTER" ]] || die 14 "cluster_name=$cluster_name but --cluster=$CLUSTER"

# ---- IP math helpers ----
ip_to_int() {
    local ip="$1" a b c d
    IFS=. read -r a b c d <<<"$ip"
    printf '%d\n' "$(( (a<<24) | (b<<16) | (c<<8) | d ))"
}

VIP_I=$(ip_to_int "$vip")
M_LO=$(ip_to_int "$metallb_pool_start")
M_HI=$(ip_to_int "$metallb_pool_end")
W_LO=$(ip_to_int "$node_pool_start")
W_HI=$(ip_to_int "$node_pool_end")
D_LO=$(ip_to_int "$dhcp_reserve_start")
D_HI=$(ip_to_int "$dhcp_reserve_end")

(( M_LO <= M_HI )) || die 10 "metallb_pool_start > metallb_pool_end"
(( W_LO <= W_HI )) || die 10 "node_pool_start > node_pool_end"
(( D_LO <= D_HI )) || die 10 "dhcp_reserve_start > dhcp_reserve_end"

# Invariant 1 — disjoint sets
ranges_overlap() { # a_lo a_hi b_lo b_hi
    local a_lo=$1 a_hi=$2 b_lo=$3 b_hi=$4
    [[ $a_lo -le $b_hi && $b_lo -le $a_hi ]]
}
point_in() { # point lo hi
    [[ $1 -ge $2 && $1 -le $3 ]]
}

point_in "$VIP_I" "$W_LO" "$W_HI" && die 10 "VIP ($vip) overlaps node pool"
point_in "$VIP_I" "$M_LO" "$M_HI" && die 10 "VIP ($vip) overlaps MetalLB pool"
point_in "$VIP_I" "$D_LO" "$D_HI" && die 10 "VIP ($vip) overlaps DHCP range"
ranges_overlap "$W_LO" "$W_HI" "$M_LO" "$M_HI" && die 10 "node pool overlaps MetalLB pool"
ranges_overlap "$W_LO" "$W_HI" "$D_LO" "$D_HI" && die 10 "node pool overlaps DHCP range"
ranges_overlap "$M_LO" "$M_HI" "$D_LO" "$D_HI" && die 10 "MetalLB pool overlaps DHCP range"

# Invariant 2 — gap rule: node pool ends at least 2 before MetalLB; MetalLB
# ends at least 2 before DHCP.
(( W_HI + 1 < M_LO )) || die 10 "gap rule: max(nodes)+1 >= min(metallb)"
(( M_HI + 1 < D_LO )) || die 10 "gap rule: max(metallb)+1 >= min(dhcp)"

# Invariant 3 — MetalLB pool >= 32
METALLB_SIZE=$(( M_HI - M_LO + 1 ))
(( METALLB_SIZE >= 32 )) || die 10 "MetalLB pool size $METALLB_SIZE < 32"

log "invariants ok: VIP=$vip | nodes=$node_pool_start..$node_pool_end (N=$((W_HI-W_LO+1))) | metallb=$metallb_pool_start..$metallb_pool_end (N=$METALLB_SIZE) | dhcp=$dhcp_reserve_start..$dhcp_reserve_end"

# ---- Render helpers ----
# {{ .key }} -> $key. Known keys are enumerated explicitly so an unknown
# placeholder surfaces as a parse error rather than a silent empty string.
declare -A KEY_TO_VAR=(
    [cluster_name]=cluster_name
    [vip]=vip
    [pod_cidr]=pod_cidr
    [service_cidr]=service_cidr
    [k8s_version]=k8s_version
    [os_image]=os_image
    [source_node]=source_node
    [template_id]=template_id
    [cp_replicas]=cp_replicas
    [cp_cpus]=cp_cpus
    [cp_memory_mib]=cp_memory_mib
    [cp_disk_storage]=cp_disk_storage
    [cp_disk_size_gb]=cp_disk_size_gb
    [worker_replicas]=worker_replicas
    [worker_cpus]=worker_cpus
    [worker_memory_mib]=worker_memory_mib
    [worker_disk_storage]=worker_disk_storage
    [worker_disk_size_gb]=worker_disk_size_gb
    [metallb_pool_start]=metallb_pool_start
    [metallb_pool_end]=metallb_pool_end
    [node_pool_start]=node_pool_start
    [node_pool_end]=node_pool_end
)

render_file() { # template_path -> stdout
    local tpl="$1"
    local content
    content=$(cat "$tpl")
    local key var val
    for key in "${!KEY_TO_VAR[@]}"; do
        var="${KEY_TO_VAR[$key]}"
        val="${!var:-}"
        # Replace {{ .key }} with val (allow leading/trailing spaces in braces).
        content=$(python3 -c "
import re, sys
key = sys.argv[1]
val = sys.argv[2]
text = sys.stdin.read()
pattern = r'{{\s*\.' + re.escape(key) + r'\s*}}'
text = re.sub(pattern, val, text)
sys.stdout.write(text)
" "$key" "$val" <<<"$content")
    done
    # Detect unresolved placeholders
    if echo "$content" | grep -qE '{{\s*\.[a-zA-Z_]+\s*}}'; then
        local leftover
        leftover=$(echo "$content" | grep -oE '{{\s*\.[a-zA-Z_]+\s*}}' | head -1)
        die 12 "unresolved template placeholder: $leftover"
    fi
    printf '%s' "$content"
}

TEMPLATES=(cluster control-plane workers metallb)
mkdir -p "$CLUSTER_DIR"

# Pre-check: no overwrite without --force
if [[ "$DRY_RUN" -eq 0 && "$FORCE" -eq 0 ]]; then
    for t in "${TEMPLATES[@]}"; do
        [[ -f "$CLUSTER_DIR/$t.yaml" ]] && die 13 "$CLUSTER_DIR/$t.yaml exists (use --force to overwrite)"
    done
fi

for t in "${TEMPLATES[@]}"; do
    tpl="$TEMPLATE_DIR/$t.tmpl.yaml"
    [[ -f "$tpl" ]] || die 11 "template missing: $tpl"
    rendered=$(render_file "$tpl")

    # Sanity-parse every YAML doc in the rendered file
    if ! echo "$rendered" | python3 -c 'import yaml,sys; list(yaml.safe_load_all(sys.stdin))' >/dev/null 2>&1; then
        die 12 "rendered $t.yaml failed YAML parse"
    fi

    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '\n# === %s.yaml ===\n%s\n' "$t" "$rendered"
    else
        tmp="$CLUSTER_DIR/$t.yaml.tmp"
        printf '%s' "$rendered" > "$tmp"
        mv "$tmp" "$CLUSTER_DIR/$t.yaml"
        log "wrote $CLUSTER_DIR/$t.yaml"
    fi
done

[[ "$DRY_RUN" -eq 1 ]] && log "dry-run complete, nothing written" || log "render complete"
