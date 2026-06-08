#!/usr/bin/env bash
# proxmox-ip-scan: carve VIP + node + MetalLB + DHCP ranges from a /24 LAN scan
# and write them into a cluster's values.env using the lowercase keys that
# cluster-manifest-render consumes. See SKILL.md for the method and exit codes.

set -euo pipefail

CLUSTER=""
IFACE=""
CIDR=""
VIP=""
VIP_FLOOR=""
WORKER_COUNT=8
METALLB_COUNT=40
DHCP_START=""
DHCP_END=""
DHCP_LEASES="/var/lib/dhcp/dhcpd.leases"
PROXMOX_HOST=""
FORCE=0
DRY_RUN=0
FIXTURE=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --cluster) CLUSTER="$2"; shift ;;
        --iface) IFACE="$2"; shift ;;
        --cidr) CIDR="$2"; shift ;;
        --vip) VIP="$2"; shift ;;
        --vip-floor) VIP_FLOOR="$2"; shift ;;
        --worker-count) WORKER_COUNT="$2"; shift ;;
        --metallb-count) METALLB_COUNT="$2"; shift ;;
        --dhcp-start) DHCP_START="$2"; shift ;;
        --dhcp-end) DHCP_END="$2"; shift ;;
        --dhcp-leases) DHCP_LEASES="$2"; shift ;;
        --proxmox-host) PROXMOX_HOST="$2"; shift ;;
        --force) FORCE=1 ;;
        --dry-run) DRY_RUN=1 ;;
        --fixture) FIXTURE="$2"; shift ;;
        -h|--help)
            echo "Usage: $0 --cluster NAME --iface IFACE --cidr CIDR [options]"
            exit 0
            ;;
        *) echo "unknown arg: $1" >&2; exit 1 ;;
    esac
    shift
done

[[ -n "$CLUSTER" && -n "$IFACE" && -n "$CIDR" ]] || { echo "--cluster, --iface, --cidr are required" >&2; exit 1; }
(( METALLB_COUNT >= 32 )) || { echo "--metallb-count must be >= 32" >&2; exit 33; }

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
CLUSTER_DIR="$REPO_ROOT/clusters/$CLUSTER"
VALUES="$CLUSTER_DIR/values.env"

log() { printf '[proxmox-ip-scan] %s\n' "$*" >&2; }
die() { local code="$1"; shift; log "FATAL (exit $code): $*"; exit "$code"; }

if [[ -z "$FIXTURE" && $EUID -ne 0 ]]; then
    die 30 "must run as root for arp-scan (or pass --fixture)"
fi

if [[ -z "$FIXTURE" ]]; then
    ip -o link show dev "$IFACE" >/dev/null 2>&1 || die 32 "interface $IFACE not found"
fi

# --- IP helpers ---
ip_to_int() { local ip="$1" a b c d; IFS=. read -r a b c d <<<"$ip"; printf '%d\n' "$(( (a<<24) | (b<<16) | (c<<8) | d ))"; }
int_to_ip() { local n=$1; printf '%d.%d.%d.%d\n' "$(((n>>24)&255))" "$(((n>>16)&255))" "$(((n>>8)&255))" "$((n&255))"; }

# --- Enumerate all host IPs in --cidr ---
enumerate_cidr() {
    local cidr="$1"
    local base mask
    base="${cidr%/*}"; mask="${cidr#*/}"
    [[ "$mask" =~ ^[0-9]+$ ]] || die 1 "bad CIDR: $cidr"
    local base_i; base_i=$(ip_to_int "$base")
    local size=$(( 1 << (32 - mask) ))
    # strip network + broadcast
    local start=$(( base_i + 1 ))
    local end=$(( base_i + size - 2 ))
    seq "$start" "$end"
}

# --- Observed set ---
observed_ips() {
    local tmp
    tmp=$(mktemp)
    if [[ -n "$FIXTURE" ]]; then
        [[ -f "$FIXTURE/arp-scan.txt" ]] && awk '/^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/ {print $1}' "$FIXTURE/arp-scan.txt" >> "$tmp"
        [[ -f "$FIXTURE/dhcpd.leases" ]] && awk '/^[[:space:]]*lease[[:space:]]+[0-9.]+/ {print $2}' "$FIXTURE/dhcpd.leases" >> "$tmp"
        [[ -f "$FIXTURE/dnsmasq.leases" ]] && awk 'NF >= 3 {print $3}' "$FIXTURE/dnsmasq.leases" >> "$tmp"
        [[ -f "$FIXTURE/proxmox-vm-ips.txt" ]] && cat "$FIXTURE/proxmox-vm-ips.txt" >> "$tmp"
    else
        arp-scan --interface="$IFACE" --localnet --plain 2>/dev/null | awk '/^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/ {print $1}' >> "$tmp" || true
        [[ -f "$DHCP_LEASES" ]] && awk '/^[[:space:]]*lease[[:space:]]+[0-9.]+/ {print $2}' "$DHCP_LEASES" >> "$tmp"
        [[ -f /var/lib/misc/dnsmasq.leases ]] && awk 'NF >= 3 {print $3}' /var/lib/misc/dnsmasq.leases >> "$tmp"
        if [[ -n "$PROXMOX_HOST" ]]; then
            # Best-effort: ask the Proxmox host for VM IPs via guest agent.
            ssh -o BatchMode=yes "$PROXMOX_HOST" '
                for vmid in $(qm list 2>/dev/null | awk "NR>1 {print \$1}"); do
                    qm agent "$vmid" network-get-interfaces 2>/dev/null |
                        grep -oE "\"ip-address\":\s*\"[0-9.]+\"" |
                        grep -oE "[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+"
                done
            ' >> "$tmp" 2>/dev/null || true
        fi
    fi
    sort -u -t. -k1,1n -k2,2n -k3,3n -k4,4n "$tmp" | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' || true
    rm -f "$tmp"
}

# --- Build free list ---
ALL_IPS=$(mktemp); trap 'rm -f "$ALL_IPS"' EXIT
enumerate_cidr "$CIDR" | while read -r i; do int_to_ip "$i"; done > "$ALL_IPS"

OBSERVED_FILE=$(mktemp); trap 'rm -f "$ALL_IPS" "$OBSERVED_FILE"' EXIT
observed_ips > "$OBSERVED_FILE"

# Exclude gateway (.1) and any existing DHCP reservation range from free pool.
EXCLUDE_FILE=$(mktemp); trap 'rm -f "$ALL_IPS" "$OBSERVED_FILE" "$EXCLUDE_FILE"' EXIT
{
    # Gateway guess — the .1 of the subnet.
    base="${CIDR%/*}"
    base_i=$(ip_to_int "$base")
    int_to_ip "$(( base_i + 1 ))"
    if [[ -n "$DHCP_START" && -n "$DHCP_END" ]]; then
        ds=$(ip_to_int "$DHCP_START"); de=$(ip_to_int "$DHCP_END")
        for ((i=ds; i<=de; i++)); do int_to_ip "$i"; done
    fi
} > "$EXCLUDE_FILE"

FREE_FILE=$(mktemp); trap 'rm -f "$ALL_IPS" "$OBSERVED_FILE" "$EXCLUDE_FILE" "$FREE_FILE"' EXIT
sort -u "$OBSERVED_FILE" "$EXCLUDE_FILE" -o "${OBSERVED_FILE}.full"
# Free = ALL − (observed ∪ exclude)
grep -v -F -x -f "${OBSERVED_FILE}.full" "$ALL_IPS" > "$FREE_FILE" || true
rm -f "${OBSERVED_FILE}.full"

# Free ordered numerically:
FREE_SORTED=$(mktemp); trap 'rm -f "$ALL_IPS" "$OBSERVED_FILE" "$EXCLUDE_FILE" "$FREE_FILE" "$FREE_SORTED"' EXIT
awk '{ split($0,a,"."); printf "%03d.%03d.%03d.%03d %s\n", a[1],a[2],a[3],a[4], $0 }' "$FREE_FILE" | sort | awk '{print $2}' > "$FREE_SORTED"

FREE_COUNT=$(wc -l < "$FREE_SORTED")
NEED=$(( 1 + WORKER_COUNT + METALLB_COUNT + 2 )) # +2 for gaps
(( FREE_COUNT >= NEED )) || die 31 "only $FREE_COUNT free IPs on $CIDR, need $NEED"

log "discovered free IPs: $FREE_COUNT (observed=$(wc -l < "$OBSERVED_FILE"))"

# --- Carve ---
mapfile -t FREE < "$FREE_SORTED"

# Filter by vip-floor if present
FREE_FILTERED=()
if [[ -n "$VIP_FLOOR" ]]; then
    floor=$(ip_to_int "$VIP_FLOOR")
    for ip in "${FREE[@]}"; do
        (( $(ip_to_int "$ip") >= floor )) && FREE_FILTERED+=("$ip")
    done
    FREE=("${FREE_FILTERED[@]}")
fi

(( ${#FREE[@]} >= NEED )) || die 31 "not enough free IPs above VIP floor"

# Pick VIP
if [[ -z "$VIP" ]]; then
    VIP="${FREE[0]}"
    FREE=("${FREE[@]:1}")
else
    # require VIP to be in the free list
    found=0
    new=()
    for ip in "${FREE[@]}"; do
        if [[ "$ip" == "$VIP" ]]; then
            found=1
        else
            new+=("$ip")
        fi
    done
    (( found == 1 )) || die 31 "requested --vip $VIP not in free set"
    FREE=("${new[@]}")
fi

# Node pool: find WORKER_COUNT consecutive IPs
find_consecutive() { # count
    local want=$1
    local -a chosen=()
    local prev=-2
    local i=0
    while (( i < ${#FREE[@]} )); do
        local cur_ip="${FREE[i]}"
        local cur; cur=$(ip_to_int "$cur_ip")
        if (( ${#chosen[@]} == 0 )) || (( cur == prev + 1 )); then
            chosen+=("$cur_ip")
        else
            chosen=("$cur_ip")
        fi
        prev=$cur
        if (( ${#chosen[@]} >= want )); then
            echo "$((i - want + 1))"
            return 0
        fi
        i=$((i+1))
    done
    return 1
}

W_START_IDX=$(find_consecutive "$WORKER_COUNT") || die 31 "could not find $WORKER_COUNT consecutive free IPs for the node pool"
NODE_POOL_START="${FREE[W_START_IDX]}"
NODE_POOL_END="${FREE[W_START_IDX + WORKER_COUNT - 1]}"

# Remove node pool IPs + one gap IP after the last node
W_END_INT=$(ip_to_int "$NODE_POOL_END")
new=()
for ip in "${FREE[@]}"; do
    i=$(ip_to_int "$ip")
    if (( i >= $(ip_to_int "$NODE_POOL_START") && i <= W_END_INT + 1 )); then
        continue
    fi
    new+=("$ip")
done
FREE=("${new[@]}")

# MetalLB: next METALLB_COUNT consecutive IPs, strictly above the node pool + gap.
M_START_IDX=$(find_consecutive "$METALLB_COUNT") || die 31 "could not find $METALLB_COUNT consecutive free IPs for MetalLB"
METALLB_POOL_START="${FREE[M_START_IDX]}"
METALLB_POOL_END="${FREE[M_START_IDX + METALLB_COUNT - 1]}"

# DHCP range — honor user-supplied; otherwise emit a placeholder envelope + warn.
if [[ -z "$DHCP_START" || -z "$DHCP_END" ]]; then
    log "WARN: --dhcp-start/--dhcp-end not provided. Emitting placeholder — operator must confirm with the router."
    M_END_INT=$(ip_to_int "$METALLB_POOL_END")
    DHCP_START=$(int_to_ip "$((M_END_INT + 2))")
    DHCP_END=$(int_to_ip "$((M_END_INT + 2 + 99))")
fi

# --- Invariant re-check (mirrors cluster-manifest-render) ---
check_overlap() { local al=$1 ah=$2 bl=$3 bh=$4; [[ $al -le $bh && $bl -le $ah ]]; }
VIP_I=$(ip_to_int "$VIP")
W_LO=$(ip_to_int "$NODE_POOL_START"); W_HI=$(ip_to_int "$NODE_POOL_END")
M_LO=$(ip_to_int "$METALLB_POOL_START"); M_HI=$(ip_to_int "$METALLB_POOL_END")
D_LO=$(ip_to_int "$DHCP_START"); D_HI=$(ip_to_int "$DHCP_END")

(( VIP_I < W_LO || VIP_I > W_HI )) || die 33 "VIP overlaps node pool"
check_overlap "$W_LO" "$W_HI" "$M_LO" "$M_HI" && die 33 "node pool overlaps metallb"
check_overlap "$M_LO" "$M_HI" "$D_LO" "$D_HI" && die 33 "metallb overlaps dhcp"
(( W_HI + 1 < M_LO )) || die 33 "gap rule violated: nodes -> metallb"
(( M_HI + 1 < D_LO )) || die 33 "gap rule violated: metallb -> dhcp"
(( M_HI - M_LO + 1 >= 32 )) || die 33 "metallb pool < 32"

# --- Emit (lowercase keys consumed by cluster-manifest-render) ---
OUT_BLOCK="# Written by proxmox-ip-scan at $(date -u +%Y-%m-%dT%H:%M:%SZ)
vip=$VIP
node_pool_start=$NODE_POOL_START
node_pool_end=$NODE_POOL_END
metallb_pool_start=$METALLB_POOL_START
metallb_pool_end=$METALLB_POOL_END
dhcp_reserve_start=$DHCP_START
dhcp_reserve_end=$DHCP_END
lan_iface=$IFACE"

if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "$OUT_BLOCK"
    exit 0
fi

mkdir -p "$CLUSTER_DIR"
if [[ -f "$VALUES" && "$FORCE" -eq 0 ]]; then
    # Merge: replace only the keys we own, preserve everything else.
    tmp=$(mktemp)
    awk -v block="$OUT_BLOCK" '
        BEGIN {
            split("vip node_pool_start node_pool_end metallb_pool_start metallb_pool_end dhcp_reserve_start dhcp_reserve_end lan_iface", owned, " ")
            for (i in owned) owned_map[owned[i]] = 1
        }
        /^[a-z_]+=/ {
            k = $0; sub(/=.*/,"",k);
            if (k in owned_map) next;
        }
        { print }
        END { print block }
    ' "$VALUES" > "$tmp"
    mv "$tmp" "$VALUES"
    log "merged IP block into existing $VALUES"
elif [[ -f "$VALUES" && "$FORCE" -eq 1 ]]; then
    echo "$OUT_BLOCK" > "$VALUES"
    log "overwrote $VALUES (--force)"
else
    echo "$OUT_BLOCK" > "$VALUES"
    log "wrote $VALUES"
fi
