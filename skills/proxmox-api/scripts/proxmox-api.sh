#!/usr/bin/env bash
# proxmox-api.sh — thin CLI over the Proxmox VE REST API for the calls this
# repo's CAPI/CAPMOX workflow actually makes. Auth + TLS live in pvapi.sh.
#
# Usage:
#   proxmox-api.sh nodes
#   proxmox-api.sh storage-status <node> <store>
#   proxmox-api.sh storage-active <store>          # checks the store on ALL nodes
#   proxmox-api.sh vms [node]                      # list VMs (cluster-wide or per node)
#   proxmox-api.sh vm-config <node> <vmid>
#   proxmox-api.sh vm-status <node> <vmid>
#   proxmox-api.sh vm-start  <node> <vmid>
#   proxmox-api.sh vm-shutdown <node> <vmid>
#   proxmox-api.sh vm-stop   <node> <vmid>
#   proxmox-api.sh clone <node> <template-vmid> <newid> [name]
#
# Reads PROXMOX_URL / PROXMOX_TOKEN_ID / PROXMOX_TOKEN_SECRET from env.
# Never hard-codes or prints credentials. See SKILL.md for exit semantics.

set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=pvapi.sh
source "$HERE/pvapi.sh"

usage() { sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

cmd="${1:-}"; [[ -n "$cmd" ]] || usage 1
shift || true

case "$cmd" in
    nodes)
        # node name + status, one per line
        pv_data /nodes | jq -r '.[] | "\(.node)\t\(.status)"'
        ;;

    storage-status)
        [[ $# -eq 2 ]] || pv_die "usage: storage-status <node> <store>"
        pv_data "/nodes/$1/storage/$2/status"
        ;;

    storage-active)
        # Used by the move-disk runbook: a shared NFS store must read active=1
        # on EVERY node before qm move-disk is safe. Prints a per-node table and
        # exits non-zero (exit 3) if any node reports active!=1.
        [[ $# -eq 1 ]] || pv_die "usage: storage-active <store>"
        store="$1"; any_inactive=0
        while IFS=$'\t' read -r node _; do
            [[ -n "$node" ]] || continue
            active=$(pv_data "/nodes/$node/storage/$store/status" 2>/dev/null \
                       | jq -r '.active // 0')
            printf '%s\tactive=%s\n' "$node" "${active:-0}"
            [[ "$active" == "1" ]] || any_inactive=1
        done < <(pv_data /nodes | jq -r '.[] | "\(.node)\t\(.status)"')
        [[ $any_inactive -eq 0 ]] || { echo "[proxmox-api] store '$store' not active on all nodes" >&2; exit 3; }
        ;;

    vms)
        if [[ $# -eq 1 ]]; then
            pv_data "/nodes/$1/qemu" | jq -r '.[] | "\(.vmid)\t\(.name // "-")\t\(.status)"'
        else
            # cluster-wide
            pv_data "/cluster/resources?type=vm" \
              | jq -r '.[] | "\(.vmid)\t\(.name // "-")\t\(.node)\t\(.status)"'
        fi
        ;;

    vm-config)
        [[ $# -eq 2 ]] || pv_die "usage: vm-config <node> <vmid>"
        pv_data "/nodes/$1/qemu/$2/config"
        ;;

    vm-status)
        [[ $# -eq 2 ]] || pv_die "usage: vm-status <node> <vmid>"
        pv_data "/nodes/$1/qemu/$2/status/current"
        ;;

    vm-start)
        [[ $# -eq 2 ]] || pv_die "usage: vm-start <node> <vmid>"
        pv_post "/nodes/$1/qemu/$2/status/start" | jq -r '.data'
        ;;

    vm-shutdown)
        [[ $# -eq 2 ]] || pv_die "usage: vm-shutdown <node> <vmid>"
        pv_post "/nodes/$1/qemu/$2/status/shutdown" | jq -r '.data'
        ;;

    vm-stop)
        [[ $# -eq 2 ]] || pv_die "usage: vm-stop <node> <vmid>"
        pv_post "/nodes/$1/qemu/$2/status/stop" | jq -r '.data'
        ;;

    clone)
        [[ $# -ge 3 ]] || pv_die "usage: clone <node> <template-vmid> <newid> [name]"
        node="$1"; tmpl="$2"; newid="$3"; name="${4:-}"
        args=(-d "newid=$newid")
        [[ -n "$name" ]] && args+=(-d "name=$name")
        pv_post "/nodes/$node/qemu/$tmpl/clone" "${args[@]}" | jq -r '.data'
        ;;

    -h|--help|help) usage 0 ;;
    *) pv_die "unknown command: $cmd (try --help)" ;;
esac
