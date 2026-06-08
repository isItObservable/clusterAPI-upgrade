# Provider config for Telmate/proxmox. All connection values come from
# variables, which should be supplied via environment (TF_VAR_*) or a
# gitignored terraform.tfvars — never hard-coded here.
#
# The Telmate provider also natively reads PM_API_URL / PM_API_TOKEN_ID /
# PM_API_TOKEN_SECRET from the environment; the explicit wiring below keeps the
# config self-documenting and lets you override per-workspace.
provider "proxmox" {
  pm_api_url          = var.pm_api_url
  pm_api_token_id     = var.pm_api_token_id
  pm_api_token_secret = var.pm_api_token_secret
  pm_tls_insecure     = var.pm_tls_insecure
}
