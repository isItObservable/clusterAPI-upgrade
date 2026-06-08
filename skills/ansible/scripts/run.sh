#!/usr/bin/env bash
# run.sh — thin wrapper around ansible-playbook for host preparation.
#
# Reads inventory + SSH key from the environment; embeds no hosts or secrets.
# Run it from anywhere; it resolves the playbook dir relative to this script.
#
# Env (read at call time):
#   ANSIBLE_INVENTORY          inventory path; default <skill>/ansible/inventory.ini
#   ANSIBLE_PRIVATE_KEY_FILE   SSH private key for the hosts (optional)
#   ANSIBLE_PLAYBOOK_BIN       ansible-playbook binary override (tests stub this)
#   LIMIT                      optional --limit pattern (subset of hosts)

set -euo pipefail

die() { printf '[ansible] FATAL: %s\n' "$*" >&2; exit 1; }

SKILL_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PLAYBOOK_DIR="$SKILL_DIR/ansible"
PLAYBOOK="$PLAYBOOK_DIR/site.yml"
APBIN="${ANSIBLE_PLAYBOOK_BIN:-ansible-playbook}"
INVENTORY="${ANSIBLE_INVENTORY:-$PLAYBOOK_DIR/inventory.ini}"

usage() {
    cat >&2 <<'EOF'
Usage: run.sh <command>
  syntax        ansible-playbook --syntax-check (no hosts needed)
  ping          ansible all -m ping (connectivity check)
  check         dry run: --check --diff (shows what would change)
  apply         real run (converges the hosts)

Env: ANSIBLE_INVENTORY (default ansible/inventory.ini),
     ANSIBLE_PRIVATE_KEY_FILE, LIMIT.
EOF
    exit 1
}

command -v "$APBIN" >/dev/null 2>&1 || die "ansible-playbook not found (set ANSIBLE_PLAYBOOK_BIN or install Ansible)"

_common_args() {
    local -a a=(-i "$INVENTORY")
    [[ -n "${ANSIBLE_PRIVATE_KEY_FILE:-}" ]] && a+=(--private-key "$ANSIBLE_PRIVATE_KEY_FILE")
    [[ -n "${LIMIT:-}" ]] && a+=(--limit "$LIMIT")
    printf '%s\n' "${a[@]}"
}

cmd="${1:-}"
case "$cmd" in
    syntax)
        # Syntax check parses the playbook + roles; no inventory hosts required.
        exec "$APBIN" "$PLAYBOOK" --syntax-check
        ;;
    ping)
        [[ -f "$INVENTORY" ]] || die "inventory not found: $INVENTORY (copy ansible/inventory.example.ini)"
        mapfile -t ARGS < <(_common_args)
        exec "${ANSIBLE_BIN:-ansible}" all "${ARGS[@]}" -m ping
        ;;
    check)
        [[ -f "$INVENTORY" ]] || die "inventory not found: $INVENTORY (copy ansible/inventory.example.ini)"
        mapfile -t ARGS < <(_common_args)
        exec "$APBIN" "$PLAYBOOK" "${ARGS[@]}" --check --diff
        ;;
    apply)
        [[ -f "$INVENTORY" ]] || die "inventory not found: $INVENTORY (copy ansible/inventory.example.ini)"
        mapfile -t ARGS < <(_common_args)
        exec "$APBIN" "$PLAYBOOK" "${ARGS[@]}"
        ;;
    ""|-h|--help) usage ;;
    *) printf '[ansible] unknown command: %s\n' "$cmd" >&2; usage ;;
esac
