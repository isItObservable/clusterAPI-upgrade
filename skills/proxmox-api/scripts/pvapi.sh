#!/usr/bin/env bash
# pvapi.sh — sourceable Proxmox VE REST helper.
#
# Wraps PVEAPIToken auth + TLS handling around the Proxmox `/api2/json` API so
# callers don't repeat curl boilerplate. Source it, then use pv_get / pv_post.
# See ../SKILL.md and ../README.md for the call catalogue.
#
# Required env (read at call time, never logged):
#   PROXMOX_URL            e.g. https://your-proxmox-host:8006
#   PROXMOX_TOKEN_ID       e.g. user@realm!tokenname   (e.g. user@realm!tokenname)
#   PROXMOX_TOKEN_SECRET   the token's UUID secret
# Optional env:
#   PROXMOX_TLS_INSECURE=1 add curl -k (self-signed Proxmox cert; default off)
#   PVAPI_CURL             curl binary/override (tests stub this); default "curl"

set -euo pipefail

pv_die() { printf '[proxmox-api] FATAL: %s\n' "$*" >&2; exit 1; }

pv_require_env() {
    [[ -n "${PROXMOX_URL:-}" ]]          || pv_die "PROXMOX_URL is not set"
    [[ -n "${PROXMOX_TOKEN_ID:-}" ]]     || pv_die "PROXMOX_TOKEN_ID is not set"
    [[ -n "${PROXMOX_TOKEN_SECRET:-}" ]] || pv_die "PROXMOX_TOKEN_SECRET is not set"
}

# Internal: run curl with auth header + flags. Args after method/path are passed
# straight to curl (e.g. -d key=value for POST bodies).
_pv_curl() {
    pv_require_env
    local method="$1" path="$2"; shift 2
    local base="${PROXMOX_URL%/}"
    local curl_bin="${PVAPI_CURL:-curl}"
    local -a flags=(-fsS -X "$method"
        -H "Authorization: PVEAPIToken=${PROXMOX_TOKEN_ID}=${PROXMOX_TOKEN_SECRET}")
    [[ "${PROXMOX_TLS_INSECURE:-0}" == "1" ]] && flags+=(-k)
    "$curl_bin" "${flags[@]}" "$@" "${base}/api2/json${path}"
}

# pv_get <path>                     → raw JSON
pv_get()  { _pv_curl GET "$1"; }
# pv_post <path> [curl -d args...]  → raw JSON
pv_post() { local p="$1"; shift; _pv_curl POST "$p" "$@"; }

# pv_data <path> → the `.data` payload only (Proxmox wraps everything in {data:})
pv_data() { pv_get "$1" | jq '.data'; }
