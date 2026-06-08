#!/usr/bin/env bash
# fake-curl.sh — a stand-in for `curl` used by the proxmox-api tests.
# Routes the requested /api2/json path to a canned fixture instead of hitting a
# real Proxmox node. Set PVAPI_CURL to this script. Auth headers are ignored.
#
# It mimics enough of curl: the LAST argument is the URL; -d args (POST body)
# are accepted and ignored. Unknown paths exit non-zero like curl -f on 404.

set -euo pipefail
FIX="$(cd "$(dirname "$0")" && pwd)"

url="${!#}"                      # last positional arg = URL
path="${url#*/api2/json}"        # strip everything up to /api2/json

case "$path" in
    /nodes)
        cat "$FIX/nodes.json" ;;
    /cluster/resources?type=vm)
        cat "$FIX/vms.json" ;;
    /nodes/*/qemu/*/status/start|/nodes/*/qemu/*/status/shutdown|/nodes/*/qemu/*/status/stop)
        printf '{"data":"UPID:pve1:fake:task:qmstatus::user@realm:"}' ;;
    /nodes/*/qemu/*/clone)
        printf '{"data":"UPID:pve1:fake:task:qmclone::user@realm:"}' ;;
    # storage status: active on every node EXCEPT legacy-nfs-on-pve2 (drives the
    # storage-active failure-path test).
    /nodes/pve2/storage/legacy-nfs/status)
        printf '{"data":{"active":0,"total":0,"used":0}}' ;;
    /nodes/*/storage/*/status)
        cat "$FIX/storage-status.json" ;;
    *)
        echo "fake-curl: no fixture for path '$path'" >&2; exit 22 ;;
esac
