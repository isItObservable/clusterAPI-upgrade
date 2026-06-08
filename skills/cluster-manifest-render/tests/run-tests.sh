#!/usr/bin/env bash
# Self-contained fixture tests for cluster-manifest-render. Renders against the
# skill's own templates/ directory in a scratch repo, so it needs nothing from
# the consuming GitOps repo.

set -euo pipefail

SKILL_DIR="$(cd "$(dirname "$0")/.." && pwd)"
RENDER="$SKILL_DIR/scripts/render.sh"
TEMPLATES="$SKILL_DIR/templates"
FIXTURE="$SKILL_DIR/tests/fixtures/example.env"

pass=0
fail=0
ok()  { printf '  PASS: %s\n' "$*"; pass=$((pass+1)); }
bad() { printf '  FAIL: %s\n' "$*"; fail=$((fail+1)); }

run_render() { # scratch_dir extra-args...
    local scratch="$1"; shift
    mkdir -p "$scratch/clusters/example"
    pushd "$scratch" >/dev/null
    set +e
    bash "$RENDER" --cluster example --templates "$TEMPLATES" "$@" >/dev/null 2>&1
    local rc=$?
    set -e
    popd >/dev/null
    return $rc
}

# --- Case 1: happy path writes four valid-YAML files with substitutions ---
echo "[1] happy path render"
s1=$(mktemp -d); trap 'rm -rf "$s1"' EXIT
mkdir -p "$s1/clusters/example"; cp "$FIXTURE" "$s1/clusters/example/values.env"
if run_render "$s1" --force; then
    for f in cluster.yaml control-plane.yaml workers.yaml metallb.yaml; do
        [[ -s "$s1/clusters/example/$f" ]] || bad "missing $f"
        python3 -c "import yaml,sys; list(yaml.safe_load_all(open(sys.argv[1])))" "$s1/clusters/example/$f" >/dev/null 2>&1 || bad "$f not valid YAML"
    done
    grep -q "192.168.1.30" "$s1/clusters/example/cluster.yaml" || bad "VIP not substituted"
    grep -q "192.168.1.31-192.168.1.38" "$s1/clusters/example/cluster.yaml" || bad "node pool not rendered"
    grep -q "storage: local-lvm" "$s1/clusters/example/control-plane.yaml" || bad "CP storage not rendered"
    grep -q "192.168.1.40-192.168.1.79" "$s1/clusters/example/metallb.yaml" || bad "MetalLB pool not rendered"
    grep -qE '{{' "$s1/clusters/example/workers.yaml" && bad "unresolved placeholder in workers.yaml"
    ok "happy path"
else
    bad "render failed on happy path"
fi

# --- Case 2: MetalLB pool < 32 rejected (exit 10) ---
echo "[2] metallb pool too small rejected"
s2=$(mktemp -d); trap 'rm -rf "$s1" "$s2"' EXIT
mkdir -p "$s2/clusters/example"
sed 's/metallb_pool_end=192.168.1.79/metallb_pool_end=192.168.1.50/' "$FIXTURE" > "$s2/clusters/example/values.env"
rc=0; run_render "$s2" --force || rc=$?
[[ $rc -eq 10 ]] && ok "exit 10 on MetalLB <32" || bad "expected exit 10, got $rc"

# --- Case 3: VIP overlaps worker pool rejected (exit 10) ---
echo "[3] VIP-node overlap rejected"
s3=$(mktemp -d); trap 'rm -rf "$s1" "$s2" "$s3"' EXIT
mkdir -p "$s3/clusters/example"
sed 's/^vip=192.168.1.30/vip=192.168.1.35/' "$FIXTURE" > "$s3/clusters/example/values.env"
rc=0; run_render "$s3" --force || rc=$?
[[ $rc -eq 10 ]] && ok "exit 10 on VIP-node overlap" || bad "expected exit 10, got $rc"

# --- Case 4: missing required var rejected (exit 11) ---
echo "[4] missing var rejected"
s4=$(mktemp -d); trap 'rm -rf "$s1" "$s2" "$s3" "$s4"' EXIT
mkdir -p "$s4/clusters/example"
grep -v '^k8s_version' "$FIXTURE" > "$s4/clusters/example/values.env"
rc=0; run_render "$s4" --force || rc=$?
[[ $rc -eq 11 ]] && ok "exit 11 on missing k8s_version" || bad "expected exit 11, got $rc"

# --- Case 5: dry-run writes nothing ---
echo "[5] dry-run writes nothing"
s5=$(mktemp -d); trap 'rm -rf "$s1" "$s2" "$s3" "$s4" "$s5"' EXIT
mkdir -p "$s5/clusters/example"; cp "$FIXTURE" "$s5/clusters/example/values.env"
run_render "$s5" --dry-run || true
[[ ! -e "$s5/clusters/example/cluster.yaml" ]] && ok "dry-run wrote no files" || bad "dry-run wrote cluster.yaml"

echo
echo "Result: $pass passed / $fail failed"
[[ $fail -eq 0 ]]
