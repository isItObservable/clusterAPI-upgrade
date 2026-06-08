#!/usr/bin/env bash
# Tests for the terraform skill. Structural HCL + secret-hygiene checks are the
# hard gate (no terraform/network needed). If terraform is installed, `fmt
# -check` is run as a soft, informational step.
set -euo pipefail

SKILL_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TF="$SKILL_DIR/terraform"
CLI="$SKILL_DIR/scripts/tf.sh"
FIX="$SKILL_DIR/tests/fixtures"

pass=0; fail=0
ok()  { printf '  PASS: %s\n' "$*"; pass=$((pass+1)); }
bad() { printf '  FAIL: %s\n' "$*"; fail=$((fail+1)); }

echo "[1] required .tf files exist"
for f in versions.tf providers.tf variables.tf main.tf outputs.tf terraform.tfvars.example; do
    [[ -f "$TF/$f" ]] && ok "$f present" || bad "$f missing"
done

echo "[2] provider is Telmate/proxmox and resource is proxmox_vm_qemu"
grep -q 'source *= *"Telmate/proxmox"' "$TF/versions.tf" && ok "Telmate/proxmox provider" || bad "provider source wrong"
grep -q 'resource "proxmox_vm_qemu"' "$TF/main.tf" && ok "proxmox_vm_qemu resource" || bad "no proxmox_vm_qemu resource"

echo "[3] token secret variable is sensitive and has no default"
# Extract the pm_api_token_secret variable block and check it.
block=$(awk '/variable "pm_api_token_secret"/{f=1} f{print} f&&/^}/{exit}' "$TF/variables.tf")
echo "$block" | grep -q 'sensitive *= *true' && ok "secret var marked sensitive" || bad "secret var not sensitive"
echo "$block" | grep -q 'default' && bad "secret var must NOT have a default" || ok "secret var has no default"

echo "[4] example tfvars does not assign the token secret"
grep -qE '^\s*pm_api_token_secret\s*=' "$TF/terraform.tfvars.example" && bad "example assigns a token secret!" || ok "example leaves secret to env"

echo "[5] no real infra values leaked in committed terraform files"
if grep -rEn '10\.0\.0\.|github_pat|cap@pve|TOKEN_SECRET=|BEGIN [A-Z ]*PRIVATE KEY' "$TF" >/dev/null 2>&1; then
    bad "forbidden pattern found in terraform/"
    grep -rEn '10\.0\.0\.|github_pat|cap@pve|TOKEN_SECRET=|BEGIN [A-Z ]*PRIVATE KEY' "$TF"
else
    ok "no forbidden infra values"
fi

echo "[6] tf.sh with no command exits non-zero (usage)"
rc=0; bash "$CLI" >/dev/null 2>&1 || rc=$?
[[ $rc -ne 0 ]] && ok "usage on no command" || bad "should fail with no command"

echo "[7] tf.sh routes a command to the terraform binary"
export TERRAFORM_BIN="$FIX/fake-terraform.sh"
out=$(bash "$CLI" init 2>&1) || { bad "init (stub) errored"; echo "$out"; }
echo "$out" | grep -q -- "-chdir=$TF" && ok "runs in the skill terraform dir" || { bad "wrong -chdir"; echo "$out"; }
echo "$out" | grep -q 'init' && ok "init forwarded" || bad "init not forwarded"

echo "[8] plan warns when no token secret is set"
out=$(env -u TF_VAR_pm_api_token_secret -u PM_API_TOKEN_SECRET TERRAFORM_BIN="$FIX/fake-terraform.sh" bash "$CLI" plan 2>&1) || true
echo "$out" | grep -q 'WARN: no token secret' && ok "warns about missing secret" || { bad "no secret warning"; echo "$out"; }

echo "[9] terraform fmt (soft, only if terraform installed)"
if command -v terraform >/dev/null 2>&1; then
    if terraform fmt -recursive -check "$TF" >/dev/null 2>&1; then
        ok "terraform fmt -check clean"
    else
        printf '  NOTE: terraform fmt would reformat files (run: terraform fmt -recursive %s)\n' "$TF"
        ok "fmt check ran (soft)"
    fi
else
    ok "fmt skipped (terraform not installed)"
fi

echo
echo "Result: $pass passed / $fail failed"
[[ $fail -eq 0 ]]
