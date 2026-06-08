---
name: terraform
description: >
  Provision standalone Proxmox VMs with Terraform using the Telmate/proxmox
  provider — clone a template (e.g. the CAPMOX golden image) into one or more
  VMs with configurable cores/memory/disk/network. All connection values
  (`pm_api_url`, `pm_api_token_id`, `pm_api_token_secret`) come from variables
  supplied via `TF_VAR_*` env or a gitignored `terraform.tfvars`; nothing is
  hard-coded and the secret is marked sensitive. Ships ready-to-run HCL plus a
  `tf.sh` wrapper (fmt/init/validate/plan/apply/destroy). Use when the user
  says "terraform a Proxmox VM", "provision a VM with terraform", "clone the
  template via terraform", or "plan/apply the proxmox terraform".
license: Apache-2.0
---

# terraform

Imperative IaC for **standalone** Proxmox VMs, using the Telmate/proxmox
provider. It clones an existing template into one or more VMs — the right tool
for the pets that sit *outside* a Kubernetes cluster's lifecycle (a bastion, a
Kind bootstrap box, the Harbor cache VM).

## When to use

- Provisioning a one-off or small fixed set of Proxmox VMs from a template.
- Standing up infra that should NOT be managed by Cluster API (e.g. the
  bootstrap/management host itself, or the Harbor VM).

## When NOT to use

- For **workload cluster nodes**. Those are declared by Cluster API / CAPMOX
  (`ProxmoxMachineTemplate` + `MachineDeployment`), which owns scale, rollout,
  and remediation. Terraforming the same VMs would create a second source of
  truth and drift against CAPI. Use the `cluster-manifest-render` /
  `clusterctl-bootstrap` skills for cluster nodes; use this skill only for
  VMs that live outside the cluster's control loop.

## Prerequisites

- Terraform 1.5+ on `PATH`.
- A Proxmox API token (id + secret). Grant it `VM.Allocate` / `VM.Clone` /
  `VM.Config.*` / `Datastore.AllocateSpace` on the target node/pool.
- A source **template** already present on the node (build it with the
  `proxmox-k8s-template` skill).

## Configuration

All connection values are variables. Supply them via environment (preferred)
so no secret ever touches a file:

```bash
export TF_VAR_pm_api_url="https://your-proxmox-host:8006/api2/json"
export TF_VAR_pm_api_token_id="user@realm!tokenname"
export TF_VAR_pm_api_token_secret="********"     # from your secret store
```

VM settings (node, template, count, cores, memory, disk, storage, bridge) come
from `terraform.tfvars` (copy `terraform.tfvars.example`) or `-var` flags. The
example file deliberately leaves `pm_api_token_secret` unset — it must come
from the environment.

## Running

`scripts/tf.sh` wraps terraform and runs in the skill's `terraform/` dir:

```bash
TF=./skills/terraform/scripts/tf.sh

$TF fmt          # formatting gate (terraform fmt -recursive -check)
$TF init         # download the Telmate provider
$TF validate     # validate the config
$TF plan         # preview
$TF apply        # create the VMs (terraform prompts to confirm)
$TF destroy      # tear them down (terraform prompts to confirm)
```

`plan`/`apply`/`destroy` warn early if no token secret is present in the
environment, so the run fails fast rather than deep inside the provider.

## Files

- `terraform/versions.tf` — Terraform + Telmate/proxmox provider pin.
- `terraform/providers.tf` — provider wiring from variables.
- `terraform/variables.tf` — all inputs (secret marked `sensitive`, no default).
- `terraform/main.tf` — `proxmox_vm_qemu` clone resource.
- `terraform/outputs.tf` — VM names / ids / default IPv4.
- `terraform/terraform.tfvars.example` — placeholder values to copy.
- `scripts/tf.sh` — the wrapper.
- `tests/run-tests.sh` — structural + secret-hygiene tests (no terraform/network needed).

## Security notes

- `*.tfvars` (except the example), `*.tfstate*`, and `.terraform/` are
  gitignored — state can contain sensitive values, so it must never be
  committed. Use a remote backend (or local-only state you keep private).
- The token secret variable has no default and is `sensitive = true`; pass it
  via `TF_VAR_pm_api_token_secret`.

## Testing

`tests/run-tests.sh` checks the HCL structure (provider source, resource type),
that the secret variable is `sensitive` with no default, that the example
tfvars doesn't assign a secret, that no real infra values are committed, and
that the `tf.sh` wrapper routes commands and warns on a missing secret. If
terraform is installed it additionally runs `fmt -check` as a soft step.

```bash
./skills/terraform/tests/run-tests.sh
```
