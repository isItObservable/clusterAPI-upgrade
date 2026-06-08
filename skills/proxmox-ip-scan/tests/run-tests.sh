#!/usr/bin/env bash
# Fixture tests for proxmox-ip-scan. No LAN, no root required.

set -euo pipefail

SKILL_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SCAN="$SKILL_DIR/scripts/scan.sh"
FIX="$SKILL_DIR/tests/fixtures"

pass=0; fail=0
ok()  { printf '  PASS: %s\n' "$*"; pass=$((pass+1)); }
bad() { printf '  FAIL: %s\n' "$*"; fail=$((fail+1)); }

# --- Case 1: happy path (dry-run, fixture-based) ---
echo "[1] happy carve on fixture"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/clusters/homelab-fixture"
pushd "$tmp" >/dev/null
out=$(bash "$SCAN" \
    --cluster homelab-fixture \
    --iface vmbr0 \
    --cidr 192.168.1.0/24 \
    --vip-floor 192.168.1.30 \
    --dhcp-start 192.168.1.100 --dhcp-end 192.168.1.199 \
    --fixture "$FIX" \
    --dry-run 2>&1)
popd >/dev/null
if echo "$out" | grep -q '^vip='; then
    ok "emitted vip"
else
    bad "no vip in output"; echo "$out"
fi
echo "$out" | grep -q '^metallb_pool_start=' || bad "no metallb_pool_start"
echo "$out" | grep -q '^metallb_pool_end=' || bad "no metallb_pool_end"
echo "$out" | grep -q '^node_pool_start=' || bad "no node_pool_start"
echo "$out" | grep -q '^dhcp_reserve_start=192.168.1.100' || bad "dhcp start honored"
# pool size >= 32 by construction
m_start=$(echo "$out" | grep '^metallb_pool_start=' | cut -d= -f2)
m_end=$(echo "$out" | grep '^metallb_pool_end=' | cut -d= -f2)
m_start_last=${m_start##*.}; m_end_last=${m_end##*.}
[[ $((m_end_last - m_start_last + 1)) -ge 32 ]] && ok "metallb pool size >= 32" || bad "metallb pool < 32"
# VIP avoids observed hosts
vip=$(echo "$out" | grep '^vip=' | cut -d= -f2)
grep -qE "^$vip[[:space:]]" "$FIX/arp-scan.txt" && bad "VIP lands on observed host" || ok "VIP avoids observed hosts"

# --- Case 2: metallb-count too small rejected ---
echo "[2] --metallb-count < 32 rejected"
rc=0
bash "$SCAN" --cluster homelab-fixture --iface vmbr0 --cidr 192.168.1.0/24 \
    --vip-floor 192.168.1.30 --metallb-count 16 \
    --dhcp-start 192.168.1.100 --dhcp-end 192.168.1.199 \
    --fixture "$FIX" --dry-run >/dev/null 2>&1 || rc=$?
[[ $rc -eq 33 ]] && ok "exit 33 on metallb-count 16" || bad "expected exit 33, got $rc"

# --- Case 3: explicit --vip honored ---
echo "[3] explicit --vip honored"
out=$(bash "$SCAN" --cluster homelab-fixture --iface vmbr0 --cidr 192.168.1.0/24 \
    --vip 192.168.1.30 \
    --dhcp-start 192.168.1.100 --dhcp-end 192.168.1.199 \
    --fixture "$FIX" --dry-run 2>&1)
echo "$out" | grep -q '^vip=192.168.1.30' && ok "VIP pinned to .30" || { bad "VIP not pinned"; echo "$out"; }

echo
echo "Result: $pass passed / $fail failed"
[[ $fail -eq 0 ]]
