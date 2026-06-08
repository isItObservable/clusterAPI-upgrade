# ansible

Idempotent **host preparation** for Kubernetes / CAPMOX nodes, packaged as a
real Ansible role (`k8s-host-prep`) plus a thin `run.sh` wrapper. This is the
"make a fresh Ubuntu box ready to join a cluster" step — not cluster
bootstrap, which stays with `kubeadm`/CAPI.

## What the role does

`ansible/roles/k8s-host-prep` converges each host to:

- **Swap off** — `swapoff -a` plus `/etc/fstab` cleanup, because the kubelet
  refuses to start with swap enabled by default.
- **Kernel modules** — `overlay` and `br_netfilter`, loaded immediately and
  persisted in `/etc/modules-load.d/k8s.conf`.
- **Sysctls** — `net.bridge.bridge-nf-call-iptables`,
  `net.bridge.bridge-nf-call-ip6tables`, and `net.ipv4.ip_forward`, written to
  `/etc/sysctl.d/99-kubernetes.conf` and reloaded.
- **containerd registry mirror (optional)** — when `registry_mirror_host` is
  set, writes `/etc/containerd/certs.d/docker.io/hosts.toml` pointing pulls at
  a pull-through cache (e.g. the Harbor VM from the `proxmox-harbor-cache`
  skill) and restarts containerd.

Tasks are idempotent — safe to re-run; they converge rather than duplicate.

## Files

```
ansible/
├── SKILL.md                          # agent-facing: when to invoke, run modes
├── README.md                         # this file
├── .gitignore                        # keeps real inventory/group_vars out of git
├── scripts/
│   └── run.sh                        # syntax/ping/check/apply wrapper
├── ansible/
│   ├── ansible.cfg
│   ├── site.yml                      # entry playbook -> k8s-host-prep
│   ├── inventory.example.ini         # copy to inventory.ini (gitignored)
│   ├── group_vars/all.example.yml    # copy to all.yml (gitignored)
│   └── roles/k8s-host-prep/
│       ├── defaults/main.yml
│       ├── tasks/main.yml
│       ├── handlers/main.yml
│       └── meta/main.yml
└── tests/
    ├── run-tests.sh                  # YAML + wrapper tests (no hosts/Ansible needed)
    └── fixtures/fake-ansible-playbook.sh
```

## Prerequisites

- Ansible 2.14+ with the `ansible.posix` and `community.general` collections:
  ```bash
  ansible-galaxy collection install ansible.posix community.general
  ```
- SSH to the targets with a sudo-capable user.

## Setup

```bash
cd skills/ansible/ansible
cp inventory.example.ini inventory.ini          # fill in real hosts
cp group_vars/all.example.yml group_vars/all.yml  # optional overrides
```

Both real files are gitignored. Keep placeholders only in the `*.example.*`
files.

## Running

`scripts/run.sh` reads config from the environment so nothing host-specific is
baked in:

| Variable | Purpose |
|---|---|
| `ANSIBLE_INVENTORY` | inventory path (default `ansible/inventory.ini`) |
| `ANSIBLE_PRIVATE_KEY_FILE` | SSH key for the hosts |
| `ANSIBLE_PLAYBOOK_BIN` / `ANSIBLE_BIN` | binary overrides (tests stub these) |
| `LIMIT` | optional `--limit` host subset |

```bash
RUN=./skills/ansible/scripts/run.sh
export ANSIBLE_INVENTORY=./skills/ansible/ansible/inventory.ini

$RUN syntax            # offline parse of the playbook + role
$RUN ping              # ansible all -m ping
$RUN check             # --check --diff: show what would change
$RUN apply             # converge the hosts
$RUN apply -e registry_mirror_host=registry.example.lan:5000   # one-off override
```

## How it fits the migration flow

A fresh node (or a VM template before it's cloned by CAPMOX) needs the kubelet
prerequisites in place. Run `check` first to preview, then `apply`. If you
operate the `proxmox-harbor-cache` Harbor VM, set `registry_mirror_host` so the
node's containerd pulls go through the cache — image pulls then survive a
docker.io outage and are faster on repeat clones.

## Testing

```bash
./skills/ansible/tests/run-tests.sh
```

The suite parses every YAML file (python3 + pyyaml), checks all role tasks are
named, runs the syntax check (real `ansible-playbook` if present, a stub
otherwise), and asserts the `run.sh` guards: a missing inventory is refused and
a provided inventory is forwarded. It needs neither live hosts nor an Ansible
install.

## Troubleshooting

| Symptom | Likely cause / fix |
|---|---|
| `couldn't resolve module/action 'ansible.posix.sysctl'` | Install the collections (see Prerequisites). |
| `inventory not found` | Copy `inventory.example.ini` → `inventory.ini`, or set `ANSIBLE_INVENTORY`. |
| `Permission denied (publickey)` | Wrong/absent `ANSIBLE_PRIVATE_KEY_FILE`, or the user isn't authorized on the host. |
| containerd mirror not used | `registry_mirror_host` empty, or containerd wasn't restarted (the handler runs only when the toml changes). |

## Roadmap

- A `kube-prereqs` task block to also install/pin `containerd` + `kubeadm`
  packages, for fully unattended node bring-up.
- Molecule scenarios to converge/verify the role in a container in CI.
