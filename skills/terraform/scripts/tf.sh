#!/usr/bin/env bash
# tf.sh — thin wrapper around terraform for the Proxmox VM config in this skill.
#
# Reads connection values from the environment (TF_VAR_* or the Telmate
# provider's PM_* vars); embeds no endpoints or secrets. Runs terraform in the
# skill's terraform/ dir unless TF_DIR overrides it.
#
# Env (read at call time):
#   TF_DIR            terraform config dir; default <skill>/terraform
#   TERRAFORM_BIN     terraform binary override (tests stub this); default "terraform"
#   TF_VAR_pm_api_url / TF_VAR_pm_api_token_id / TF_VAR_pm_api_token_secret
#                     connection values (preferred over committing tfvars)

set -euo pipefail

die() { printf '[terraform] FATAL: %s\n' "$*" >&2; exit 1; }

SKILL_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TF_DIR="${TF_DIR:-$SKILL_DIR/terraform}"
TFBIN="${TERRAFORM_BIN:-terraform}"

usage() {
    cat >&2 <<'EOF'
Usage: tf.sh <command> [extra terraform args]
  fmt           terraform fmt -recursive -check (formatting gate)
  init          terraform init
  validate      terraform validate (after init)
  plan          terraform plan
  apply         terraform apply (terraform prompts for confirmation)
  destroy       terraform destroy (terraform prompts for confirmation)

Connection via env (preferred):
  export TF_VAR_pm_api_url=... TF_VAR_pm_api_token_id=... TF_VAR_pm_api_token_secret=...
EOF
    exit 1
}

command -v "$TFBIN" >/dev/null 2>&1 || die "terraform not found (set TERRAFORM_BIN or install Terraform)"
[[ -d "$TF_DIR" ]] || die "terraform dir not found: $TF_DIR"

_tf() { "$TFBIN" -chdir="$TF_DIR" "$@"; }

# apply/destroy touch real infra — warn if the secret isn't present so the run
# doesn't fail deep inside the provider.
_check_conn() {
    [[ -n "${TF_VAR_pm_api_token_secret:-}${PM_API_TOKEN_SECRET:-}" ]] \
        || printf '[terraform] WARN: no token secret in env (TF_VAR_pm_api_token_secret / PM_API_TOKEN_SECRET)\n' >&2
}

cmd="${1:-}"; shift || true
case "$cmd" in
    fmt)      "$TFBIN" fmt -recursive -check "$TF_DIR" ;;
    init)     _tf init "$@" ;;
    validate) _tf validate "$@" ;;
    plan)     _check_conn; _tf plan "$@" ;;
    apply)    _check_conn; _tf apply "$@" ;;
    destroy)  _check_conn; _tf destroy "$@" ;;
    ""|-h|--help) usage ;;
    *) printf '[terraform] unknown command: %s\n' "$cmd" >&2; usage ;;
esac
