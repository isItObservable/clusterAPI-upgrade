# terraform

Imperative Infrastructure-as-Code for **standalone** Proxmox VMs, using the
[Telmate/proxmox](https://registry.terraform.io/providers/Telmate/proxmox)
provider. It clones an existing template into one or more VMs with configurable
CPU/memory/disk/network — the right tool for the machines that live *outside* a
Kubernetes cluster's lifecycle.

## Terraform vs Cluster API — pick the right layer

This repo's primary IaC for *workload cluster nodes* is **Cluster API /
CAPMOX** — `ProxmoxMachineTemplate` + `MachineDeployment` declare the nodes, and
CAPI owns their scale, rollout, and remediation. Do **not** Terraform those
same VMs: you'd create a second source of truth and drift against CAPI.

Use this Terraform skill for VMs that should *not* be in the cluster's control
loop:

- the management / bootstrap host itself,
- a Harbor pull-through cache VM (see `proxmox-harbor-cache`),
- a bastion or other long-lived pet.

For cluster nodes, reach for `cluster-manifest-render`, `cluster-manifest-commit`,
and `clusterctl-bootstrap` instead.

## Files

```
terraform/
├── SKILL.md                          # agent-facing: when to invoke, commands
├── README.md                         # this file
├── .gitignore                        # state, caches, real tfvars stay out of git
├── scripts/
│   └── tf.sh                         # fmt/init/validate/plan/apply/destroy wrapper
├── terraform/
│   ├── versions.tf                   # terraform + Telmate/proxmox pin
│   ├── providers.tf                  # provider config from variables
│   ├── variables.tf                  # inputs (secret = sensitive, no default)
│   ├── main.tf                       # proxmox_vm_qemu clone resource
│   ├── outputs.tf                    # names / ids / default IPv4
│   └── terraform.tfvars.example      # copy to terraform.tfvars (gitignored)
└── tests/
    ├── run-tests.sh                  # structural + secret-hygiene tests
    └── fixtures/fake-terraform.sh
```

## Prerequisites

- Terraform 1.5+.
- A Proxmox API token with clone/allocate privileges on the target node/pool.
- A source template on the node (build it with the `proxmox-k8s-template`
  skill).

## Configuration

Connection values are variables; supply them from the environment so secrets
never hit a file:

```bash
export TF_VAR_pm_api_url="https://your-proxmox-host:8006/api2/json"
export TF_VAR_pm_api_token_id="user@realm!tokenname"
export TF_VAR_pm_api_token_secret="********"      # from your secret store
```

VM settings come from `terraform.tfvars` (copy the example) or `-var`:

```bash
cd skills/terraform/terraform
cp terraform.tfvars.example terraform.tfvars      # then edit (gitignored)
```

| Variable | Default | Purpose |
|---|---|---|
| `target_node` | — | Proxmox node to create on |
| `template_name` | — | template to clone |
| `name_prefix` | `tf-node` | VM name prefix (index appended) |
| `vm_count` | `1` | how many VMs |
| `cores` / `memory` | `2` / `4096` | vCPU / MiB |
| `disk_size` / `storage` | `40G` / `local-lvm` | boot disk |
| `network_bridge` | `vmbr0` | NIC bridge |

## Running

```bash
TF=./skills/terraform/scripts/tf.sh

$TF fmt          # terraform fmt -recursive -check
$TF init         # download the provider
$TF validate     # validate config
$TF plan         # preview
$TF apply        # create (terraform confirms)
$TF destroy      # tear down (terraform confirms)
```

`plan`/`apply`/`destroy` print a warning if no token secret is in the
environment, so you fail fast instead of deep inside the provider.

## Security notes

- `*.tfstate*`, `.terraform/`, and `*.tfvars` (except the example) are
  gitignored. **State can contain sensitive values** — never commit it; prefer
  a remote backend.
- The `pm_api_token_secret` variable is `sensitive = true` and has no default;
  pass it via `TF_VAR_pm_api_token_secret`.
- The committed `terraform.tfvars.example` uses placeholders only and leaves
  the secret to the environment.

## Testing

```bash
./skills/terraform/tests/run-tests.sh
```

Hard checks (no terraform or network needed): required files exist, the
provider is `Telmate/proxmox` and the resource is `proxmox_vm_qemu`, the secret
variable is `sensitive` with no default, the example tfvars assigns no secret,
no real infra values are committed, and `tf.sh` routes commands / warns on a
missing secret. If terraform is installed, `fmt -check` runs as a soft step.

## Troubleshooting

| Symptom | Likely cause / fix |
|---|---|
| `Failed to query available provider packages` | `terraform init` needs network to fetch Telmate/proxmox. |
| `401 Unauthorized` from the provider | token id/secret wrong, or missing privilege on the node/pool. |
| `clone failed: ... no such template` | `template_name` doesn't exist on `target_node`. |
| state asks to recreate everything | you're running against a different/empty state — check your backend / working dir. |

## Roadmap

- cloud-init wiring (`ciuser`/`sshkeys`/`ipconfig0`) so cloned VMs come up with
  a known login and static IP without a second config step.
- An optional remote backend example (e.g. S3-compatible / Postgres) so state
  isn't local-only for teams.
