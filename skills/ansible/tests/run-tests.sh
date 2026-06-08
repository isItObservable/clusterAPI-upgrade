#!/usr/bin/env bash
# Tests for the ansible skill. Validates the playbook/role YAML and the run.sh
# wrapper logic. Uses a real ansible-playbook --syntax-check when Ansible is
# installed; otherwise validates YAML with python3/pyyaml and stubs the binary.
set -euo pipefail

SKILL_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PLAYBOOK_DIR="$SKILL_DIR/ansible"
RUN="$SKILL_DIR/scripts/run.sh"
FIX="$SKILL_DIR/tests/fixtures"

pass=0; fail=0
ok()  { printf '  PASS: %s\n' "$*"; pass=$((pass+1)); }
bad() { printf '  FAIL: %s\n' "$*"; fail=$((fail+1)); }

echo "[1] all playbook/role YAML parses"
if command -v python3 >/dev/null 2>&1 && python3 -c 'import yaml' 2>/dev/null; then
    rc=0
    while IFS= read -r f; do
        python3 -c 'import sys,yaml; list(yaml.safe_load_all(open(sys.argv[1])))' "$f" \
            || { bad "YAML parse failed: $f"; rc=1; }
    done < <(find "$PLAYBOOK_DIR" -type f \( -name '*.yml' -o -name '*.yaml' \))
    [[ $rc -eq 0 ]] && ok "all YAML files parse"
else
    ok "YAML parse skipped (no python3/pyyaml)"
fi

echo "[2] every role task has a name (lint-ish)"
if command -v python3 >/dev/null 2>&1 && python3 -c 'import yaml' 2>/dev/null; then
    unnamed=$(python3 - "$PLAYBOOK_DIR/roles/k8s-host-prep/tasks/main.yml" <<'PY'
import sys, yaml
tasks = yaml.safe_load(open(sys.argv[1])) or []
print(sum(1 for t in tasks if isinstance(t, dict) and "name" not in t))
PY
)
    [[ "$unnamed" == "0" ]] && ok "all tasks named" || bad "$unnamed unnamed task(s)"
else
    ok "task-name check skipped (no python3/pyyaml)"
fi

echo "[3] syntax check passes"
if command -v ansible-playbook >/dev/null 2>&1; then
    ( cd "$PLAYBOOK_DIR" && bash "$RUN" syntax ) >/dev/null 2>&1 && ok "ansible-playbook --syntax-check ok" || bad "syntax check failed"
else
    export ANSIBLE_PLAYBOOK_BIN="$FIX/fake-ansible-playbook.sh"
    out=$(bash "$RUN" syntax 2>&1) || { bad "stub syntax failed"; echo "$out"; }
    echo "$out" | grep -q 'syntax OK' && ok "syntax (stub) ok" || bad "stub did not report syntax ok"
fi

echo "[4] check/apply refuse a missing inventory"
export ANSIBLE_PLAYBOOK_BIN="$FIX/fake-ansible-playbook.sh"
export ANSIBLE_INVENTORY="$SKILL_DIR/tests/does-not-exist.ini"
rc=0; bash "$RUN" check >/dev/null 2>&1 || rc=$?
[[ $rc -ne 0 ]] && ok "check refuses missing inventory" || bad "check should fail without inventory"

echo "[5] apply passes inventory through to ansible-playbook"
tmpinv="$(mktemp)"; printf '[k8s_hosts]\nnode-a ansible_host=127.0.0.1\n' > "$tmpinv"
export ANSIBLE_INVENTORY="$tmpinv"
out=$(bash "$RUN" apply 2>&1) || { bad "apply (stub) errored"; echo "$out"; }
echo "$out" | grep -q -- "-i $tmpinv" && ok "inventory passed to ansible-playbook" || { bad "inventory not forwarded"; echo "$out"; }
rm -f "$tmpinv"

echo "[6] example inventory + group_vars are present (not real ones)"
[[ -f "$PLAYBOOK_DIR/inventory.example.ini" ]] && ok "inventory.example.ini present" || bad "missing inventory.example.ini"
[[ ! -f "$PLAYBOOK_DIR/inventory.ini" ]] && ok "no committed inventory.ini" || bad "inventory.ini should not be committed"

echo
echo "Result: $pass passed / $fail failed"
[[ $fail -eq 0 ]]
