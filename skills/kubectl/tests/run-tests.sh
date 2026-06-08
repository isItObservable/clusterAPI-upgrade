#!/usr/bin/env bash
# Fixture tests for the kubectl skill. No live cluster: KUBECTL_BIN points at
# tests/fixtures/fake-kubectl.sh, which serves canned output.
set -euo pipefail

SKILL_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CLI="$SKILL_DIR/scripts/kctl.sh"
FIX="$SKILL_DIR/tests/fixtures"

export KUBECTL_BIN="$FIX/fake-kubectl.sh"
export KCONTEXT="mgmt-admin@mgmt"

pass=0; fail=0
ok()  { printf '  PASS: %s\n' "$*"; pass=$((pass+1)); }
bad() { printf '  FAIL: %s\n' "$*"; fail=$((fail+1)); }

echo "[1] contexts lists kubeconfig contexts"
out=$(bash "$CLI" contexts)
echo "$out" | grep -q '^mgmt-admin@mgmt$' && ok "mgmt context listed" || { bad "context missing"; echo "$out"; }

echo "[2] nodes reports Ready/version"
out=$(bash "$CLI" nodes)
echo "$out" | grep -q '^cp-0	True	v1.30.2' && ok "cp-0 Ready" || { bad "cp-0 row wrong"; echo "$out"; }

echo "[3] wait-nodes returns 0 when all Ready"
rc=0; out=$(bash "$CLI" wait-nodes 30 2>/dev/null) || rc=$?
[[ $rc -eq 0 ]] && ok "exit 0 when all Ready" || { bad "expected 0, got $rc"; echo "$out"; }

echo "[4] wait-nodes returns 3 on timeout when a node is NotReady"
rc=0; FAKE_NODE_NOTREADY=1 out=$(FAKE_NODE_NOTREADY=1 bash "$CLI" wait-nodes 0 2>/dev/null) || rc=$?
[[ $rc -eq 3 ]] && ok "exit 3 on timeout" || { bad "expected 3, got $rc"; echo "$out"; }

echo "[5] capi-clusters lists the Cluster object"
out=$(bash "$CLI" capi-clusters)
echo "$out" | grep -q 'demo	Provisioned' && ok "demo cluster listed" || { bad "cluster missing"; echo "$out"; }

echo "[6] machines lists CAPI machines with node refs"
out=$(bash "$CLI" machines)
echo "$out" | grep -q 'demo-cp-abc	Running	cp-0' && ok "cp machine listed" || { bad "machine missing"; echo "$out"; }

echo "[7] capi-health exits 0 when all Ready"
if command -v jq >/dev/null 2>&1; then
    rc=0; out=$(bash "$CLI" capi-health 2>/dev/null) || rc=$?
    [[ $rc -eq 0 ]] && ok "exit 0 healthy" || { bad "expected 0, got $rc"; echo "$out"; }
    echo "[8] capi-health exits 3 when a CAPI object is not Ready"
    rc=0; out=$(FAKE_CAPI_BAD=1 bash "$CLI" capi-health 2>/dev/null) || rc=$?
    [[ $rc -eq 3 ]] && ok "exit 3 unhealthy" || { bad "expected 3, got $rc"; echo "$out"; }
else
    ok "capi-health tests skipped (jq not installed)"
fi

echo "[9] drain without --yes is refused"
rc=0; bash "$CLI" drain worker-0 >/dev/null 2>&1 || rc=$?
[[ $rc -ne 0 ]] && ok "drain refused without --yes" || bad "drain should refuse without --yes"

echo "[10] drain --yes proceeds"
out=$(bash "$CLI" drain worker-0 --yes)
echo "$out" | grep -q 'drained' && ok "drain --yes ran" || { bad "drain --yes failed"; echo "$out"; }

echo
echo "Result: $pass passed / $fail failed"
[[ $fail -eq 0 ]]
