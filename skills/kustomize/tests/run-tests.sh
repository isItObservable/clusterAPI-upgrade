#!/usr/bin/env bash
# Tests for the kustomize skill. Builds the bundled example overlays. Prefers a
# real builder (standalone kustomize, else `kubectl kustomize`); if neither is
# installed it falls back to a canned stub so the dispatcher logic still runs.
set -euo pipefail

SKILL_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CLI="$SKILL_DIR/scripts/kz.sh"
EX="$SKILL_DIR/examples"
FIX="$SKILL_DIR/tests/fixtures"

pass=0; fail=0
ok()  { printf '  PASS: %s\n' "$*"; pass=$((pass+1)); }
bad() { printf '  FAIL: %s\n' "$*"; fail=$((fail+1)); }

if command -v kustomize >/dev/null 2>&1; then
    echo "(using real kustomize)"
elif command -v kubectl >/dev/null 2>&1; then
    echo "(using kubectl kustomize fallback)"
else
    echo "(no real builder; using stub)"
    export KUSTOMIZE_BIN="$FIX/fake-kustomize.sh"
fi

echo "[1] build renders the dev overlay with the namePrefix applied"
out=$(bash "$CLI" build "$EX/overlays/dev")
echo "$out" | grep -q 'name: dev-sample-addon' && ok "dev- prefix applied" || { bad "prefix missing"; echo "$out"; }
echo "$out" | grep -q 'kind: Deployment' && ok "Deployment rendered" || bad "no Deployment"

echo "[2] build on a missing overlay dir fails"
rc=0; bash "$CLI" build "$EX/overlays/nope" >/dev/null 2>&1 || rc=$?
[[ $rc -ne 0 ]] && ok "missing overlay rejected" || bad "should reject missing overlay"

echo "[3] build on a dir without kustomization.yaml fails"
rc=0; bash "$CLI" build "$EX" >/dev/null 2>&1 || rc=$?
[[ $rc -ne 0 ]] && ok "non-kustomize dir rejected" || bad "should reject non-kustomize dir"

echo "[4] validate succeeds (offline structural check)"
# The stub only knows the dev overlay; with a real builder either works.
target="$EX/overlays/prod"; [[ -n "${KUSTOMIZE_BIN:-}" ]] && target="$EX/overlays/dev"
rc=0; out=$(bash "$CLI" validate "$target" 2>&1) || rc=$?
[[ $rc -eq 0 ]] && ok "validate passed" || { bad "validate failed ($rc)"; echo "$out"; }

echo "[5] list finds base + both overlays"
out=$(bash "$CLI" list "$EX")
echo "$out" | grep -q '/base$' && ok "base listed" || { bad "base missing"; echo "$out"; }
echo "$out" | grep -q '/overlays/dev$' && ok "dev overlay listed" || bad "dev missing"
echo "$out" | grep -q '/overlays/prod$' && ok "prod overlay listed" || bad "prod missing"

echo "[6] apply without --yes is refused"
rc=0; bash "$CLI" apply "$EX/overlays/dev" >/dev/null 2>&1 || rc=$?
[[ $rc -ne 0 ]] && ok "apply refused without --yes" || bad "apply should refuse without --yes"

echo
echo "Result: $pass passed / $fail failed"
[[ $fail -eq 0 ]]
