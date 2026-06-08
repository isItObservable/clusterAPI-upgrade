---
name: ansible
description: >
  Prepare Linux hosts to be Kubernetes / CAPMOX nodes with an idempotent
  Ansible role: disable swap, load the required kernel modules (overlay,
  br_netfilter), apply the bridge/forwarding sysctls, and optionally point
  containerd at a pull-through registry mirror (e.g. a Harbor cache VM). Hosts
  and SSH keys come from inventory + environment — no hosts, IPs, or secrets
  are embedded. Ships a runnable `site.yml`, a `k8s-host-prep` role, and a
  `run.sh` wrapper with syntax/ping/check/apply modes. Use when the user says
  "prep the hosts", "run host prep", "disable swap and load modules with
  ansible", "configure the containerd mirror", or "ansible check/apply".
license: Apache-2.0
---

# ansible

Idempotent host preparation for Kubernetes / CAPMOX nodes, packaged as a real
Ansible role plus a thin runner. It is the "get a fresh Ubuntu box ready to
join a cluster" step: swap off, kernel modules + sysctls in place, and (when
you run a cache) containerd pointed at a pull-through registry mirror.

## What it does

The `k8s-host-prep` role (`ansible/roles/k8s-host-prep`):

1. **Swap off** at runtime and in `/etc/fstab` (kubelet refuses swap by default).
2. **Kernel modules** `overlay` + `br_netfilter`, loaded now and persisted via
   `/etc/modules-load.d/k8s.conf`.
3. **Sysctls** `bridge-nf-call-iptables/ip6tables` and `ip_forward`, written to
   `/etc/sysctl.d/99-kubernetes.conf` and reloaded.
4. **containerd registry mirror** (optional): when `registry_mirror_host` is
   set, writes `/etc/containerd/certs.d/docker.io/hosts.toml` and restarts
   containerd — so image pulls survive a docker.io outage and go through your
   cache.

Every task is idempotent: re-running converges instead of duplicating state.

## When to use

- Bringing up new worker/CP hosts before they join (or before baking a
  template, if you prep at the VM layer).
- Rolling a sysctl/module change across an existing pool.
- Wiring an existing fleet to a newly stood-up Harbor pull-through cache.

## Do NOT use

- To install Kubernetes itself or bootstrap a cluster — that's `kubeadm` /
  CAPI's job. This skill only preps the host OS.
- To store inventories or SSH keys. Inventory comes from
  `ansible/inventory.ini` (gitignored) and keys from the environment.

## Prerequisites

- Ansible (`ansible-playbook`) 2.14+ on the control host, with collections
  `ansible.posix` and `community.general` (used for `sysctl`, `mount`,
  `modprobe`). Install: `ansible-galaxy collection install ansible.posix community.general`.
- SSH access to the target hosts with a sudo-capable user.
- Copy `ansible/inventory.example.ini` → `ansible/inventory.ini` and fill in
  real hosts. Optionally copy `ansible/group_vars/all.example.yml` →
  `ansible/group_vars/all.yml` to override defaults.

## Running

`scripts/run.sh` wraps `ansible-playbook` and reads config from the environment:

| Command | Runs | Needs hosts? |
| --- | --- | --- |
| `syntax` | `ansible-playbook --syntax-check` | no |
| `ping` | `ansible all -m ping` | yes |
| `check` | `--check --diff` (dry run) | yes |
| `apply` | the real converge | yes |

```bash
export ANSIBLE_INVENTORY=./skills/ansible/ansible/inventory.ini
export ANSIBLE_PRIVATE_KEY_FILE=~/.ssh/id_ed25519   # from your store, not here

./skills/ansible/scripts/run.sh syntax    # offline parse
./skills/ansible/scripts/run.sh ping      # connectivity
./skills/ansible/scripts/run.sh check     # what would change
./skills/ansible/scripts/run.sh apply     # converge
```

Override a single value without editing files:

```bash
./skills/ansible/scripts/run.sh apply -e registry_mirror_host=registry.example.lan:5000
```

(Extra `ansible-playbook` args after the command are forwarded.)

## Testing

`tests/run-tests.sh` validates every playbook/role YAML file, checks that all
role tasks are named, runs the syntax check (real `ansible-playbook` when
installed, a stub otherwise), and asserts the `run.sh` guards — missing
inventory is refused, and a provided inventory is forwarded to
`ansible-playbook`. No live hosts and no Ansible install are required for the
suite to pass.

```bash
./skills/ansible/tests/run-tests.sh
```

## Security notes

- `ansible/inventory.ini` and `ansible/group_vars/all.yml` are gitignored; only
  the `*.example.*` templates (with placeholder hosts) are committed.
- SSH keys are referenced via `ANSIBLE_PRIVATE_KEY_FILE` at runtime, never
  committed.

## Assets in this skill directory

- `ansible/site.yml` — entry playbook.
- `ansible/roles/k8s-host-prep/` — the role (defaults, tasks, handlers, meta).
- `ansible/ansible.cfg`, `ansible/inventory.example.ini`, `ansible/group_vars/all.example.yml`.
- `scripts/run.sh` — syntax/ping/check/apply wrapper.
- `tests/run-tests.sh` + `tests/fixtures/` — YAML + wrapper tests (no hosts).
