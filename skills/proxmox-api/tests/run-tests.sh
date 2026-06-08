#!/usr/bin/env bash
# Fixture tests for proxmox-api. No live Proxmox node required: PVAPI_CURL is
# pointed at tests/fixtures/fake-curl.sh, which serves canned JSON.

set -euo pipefail

SKILL_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CLI="$SKILL_DIR/scripts/proxmox-api.sh"
FIX="$SKILL_DIR/tests/fixtures"

export PVAPI_CURL="$FIX/fake-curl.sh"
export PROXMOX_URL="https://proxmox.test:8006"
export PROXMOX_TOKEN_ID="user@realm!tokenname"
export PROXMOX_TOKEN_SECRET="fixture-secret-not-real"

pass=0; fail=0
ok()  { printf '  PASS: %s\n' "$*"; pass=$((pass+1)); }
bad() { printf '  FAIL: %s\n' "$*"; fail=$((fail+1)); }

echo "[1] nodes lists both nodes"
out=$(bash "$CLI" nodes)
echo "$out" | grep -q '^pve1[[:space:]]online' && ok "pve1 online" || { bad "pve1 missing"; echo "$out"; }
echo "$out" | grep -q '^pve2[[:space:]]online' && ok "pve2 online" || bad "pve2 missing"

echo "[2] storage-status returns active=1 json"
out=$(bash "$CLI" storage-status pve1 shared-nfs)
[[ "$(echo "$out" | jq -r '.active')" == "1" ]] && ok "active=1" || { bad "active not 1"; echo "$out"; }

echo "[3] storage-active passes when active on all nodes"
rc=0; out=$(bash "$CLI" storage-active shared-nfs 2>&1) || rc=$?
[[ $rc -eq 0 ]] && ok "exit 0 for healthy store" || { bad "expected 0, got $rc"; echo "$out"; }
echo "$out" | grep -q 'pve2	active=1' && ok "pve2 reported active=1" || bad "pve2 not active=1"

echo "[4] storage-active fails (exit 3) when a node is inactive"
rc=0; out=$(bash "$CLI" storage-active legacy-nfs 2>&1) || rc=$?
[[ $rc -eq 3 ]] && ok "exit 3 for partially-inactive store" || { bad "expected 3, got $rc"; echo "$out"; }

echo "[5] vms (cluster-wide) lists the CP and the template"
out=$(bash "$CLI" vms)
echo "$out" | grep -q '^120	demo-cp	pve1	running' && ok "cp listed" || { bad "cp missing"; echo "$out"; }
echo "$out" | grep -q '9000' && ok "template listed" || bad "template missing"

echo "[6] vm-start returns a UPID task id"
out=$(bash "$CLI" vm-start pve1 120)
echo "$out" | grep -q '^UPID:' && ok "got UPID" || { bad "no UPID"; echo "$out"; }

echo "[7] missing env is a hard error"
rc=0; ( unset PROXMOX_URL; bash "$CLI" nodes ) >/dev/null 2>&1 || rc=$?
[[ $rc -ne 0 ]] && ok "fails without PROXMOX_URL" || bad "should have failed without PROXMOX_URL"

echo
echo "Result: $pass passed / $fail failed"
[[ $fail -eq 0 ]]
