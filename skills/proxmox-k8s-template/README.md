---
name: proxmox-k8s-template
description: Build a Proxmox VM template ready to be cloned by CAPMOX (cluster-api-provider-proxmox) as a Kubernetes node. Ubuntu 24.04 base, pinned kubelet/kubeadm/kubectl, containerd, cloud-init, kernel modules, sysctls — everything CAPMOX needs in a clone-and-go image.
inputs:
  - Proxmox API token (or SSH + root on a node, depending on path)
  - A Proxmox storage pool and network bridge
  - Desired Kubernetes version (patch-level, e.g. 1.35.3-1.1)
outputs:
  - A Proxmox VM template at VMID of your choice, convertible to CAPMOX sourceNode/templateID
preconditions:
  - Proxmox VE 8.x or later with a node reachable over HTTPS (for API path) or SSH (for bash/Ansible paths)
  - Outbound internet on the build VM (to pkgs.k8s.io and registry.k8s.io) — or an air-gapped mirror
---

# Proxmox Kubernetes Template Builder

A pragmatic replacement for [`kubernetes-sigs/image-builder`](https://github.com/kubernetes-sigs/image-builder) when it won't cooperate. Three build paths (bash, Ansible, API-only), one artifact: a Proxmox VM template that CAPMOX can clone into a ready-to-join Kubernetes node in under a minute.

Takes about 10 minutes end-to-end per template. No Packer, no HCL, no provisioner plugins to argue with.

---

## What the template ships with

- Ubuntu 24.04 cloud image, resized to 20 GB (overridable with `DISK_SIZE`)
- `qemu-guest-agent` enabled — CAPMOX uses it for IP discovery on provisioned VMs
- `cloud-init` on the NoCloud datasource via Proxmox's `ide2` drive
- `containerd` with `SystemdCgroup = true`, `runc` installed
- `kubelet` / `kubeadm` / `kubectl` pinned to a specific patch (e.g. `1.35.3-1.1`) from `pkgs.k8s.io`, held with `apt-mark hold`
- Kernel modules (`overlay`, `br_netfilter`) in `/etc/modules-load.d/k8s.conf`
- kubeadm sysctls in `/etc/sysctl.d/k8s.conf`
- Swap disabled in `/etc/fstab`
- kubeadm container images pre-pulled (best-effort — significantly shortens `kubeadm join`)
- `/etc/machine-id` truncated and SSH host keys removed so each clone gets a fresh identity

---

## Prerequisites

### On the Proxmox side

- Proxmox VE 8.x or later on at least one node
- A storage pool accessible to the build node (`local-lvm`, ZFS, NFS, CephFS — anything that works with `qm`)
- A Proxmox API token. **Scope it to a role, not root.** A minimum set of privileges:

  ```
  VM.Allocate
  VM.Clone
  VM.Config.Disk
  VM.Config.CDROM
  VM.Config.CPU
  VM.Config.Memory
  VM.Config.Network
  VM.Config.Options
  VM.Monitor
  VM.PowerMgmt
  VM.Audit
  Datastore.AllocateSpace
  Datastore.Audit
  ```

  An example role creation with `pveum`:

  ```bash
  pveum role add CapmoxTemplateBuilder -privs "VM.Allocate VM.Clone \
    VM.Config.Disk VM.Config.CDROM VM.Config.CPU VM.Config.Memory \
    VM.Config.Network VM.Config.Options VM.Monitor VM.PowerMgmt \
    VM.Audit Datastore.AllocateSpace Datastore.Audit"
  pveum user add capmox@pve
  pveum user token add capmox@pve automation --privsep 0
  pveum aclmod / -user capmox@pve -role CapmoxTemplateBuilder
  ```

### On the workstation (pick per path)

| Path | Required |
|---|---|
| Bash | SSH + root on a Proxmox node |
| Ansible | `ansible-core` 2.14+, SSH access to the node |
| API-only | `curl`, `jq`, `openssl`, a cloud-init-capable source template already on the cluster with QGA running |

For paths that install Kubernetes inside the VM, the build VM needs outbound internet to `pkgs.k8s.io` and `registry.k8s.io`. Air-gapped users: see Troubleshooting.

---

## Three build paths

| Path | Pick when | Entry point |
|---|---|---|
| **Bash on the node** | You have SSH + root on a Proxmox node and want minimum dependencies | `build-template.sh` |
| **Ansible** | You already run Ansible against your Proxmox nodes | `ansible/playbook.yml` |
| **API-only** | You have no SSH to the Proxmox host — only an API token and an existing QGA-capable source template | `api/build-via-api.sh` |

All three produce the same artifact.

### Path 1 — Bash on the Proxmox node

```bash
scp build-template.sh root@<proxmox-node>:/root/
ssh root@<proxmox-node> \
  VMID=130 \
  STORAGE=<your-storage> \
  BRIDGE=<your-bridge> \
  /root/build-template.sh
```

Overridable environment variables (defaults shown):

| Variable | Default | Purpose |
|---|---|---|
| `VMID` | `130` | Proxmox VM ID for the resulting template |
| `VM_NAME` | `ubuntu-2404-k8s-<K8S_MINOR>` | Display name in the Proxmox UI |
| `STORAGE` | `local-lvm` | Proxmox storage pool for the boot disk |
| `BRIDGE` | `vmbr0` | Network bridge |
| `MEMORY_MB` | `4096` | RAM during build (also the template's default) |
| `CORES` | `2` | CPU cores |
| `DISK_SIZE` | `20G` | Resized cloud-image disk |
| `K8S_VERSION` | `1.35.3-1.1` | apt package version (must exist in `pkgs.k8s.io/<K8S_MINOR>`) |
| `K8S_MINOR` | `v1.35` | `pkgs.k8s.io` repo minor |
| `UBUNTU_RELEASE` | `noble` | Ubuntu release codename |
| `CLOUD_IMG_URL` | Ubuntu cloud image URL | Base cloud image |
| `WORK_DIR` | `/var/lib/vz/template/qcow` | Download cache |

### Path 2 — Ansible

```bash
cd ansible/
ansible-playbook -i inventory.yml playbook.yml
```

Same variables, declared under the target host's `vars:` in `inventory.yml`. A good fit if you're already running Ansible for Proxmox maintenance.

### Path 3 — API-only (no SSH)

```bash
export PROXMOX_URL="https://<host>:8006"
export PROXMOX_TOKEN_ID="capmox@pve!automation"
export PROXMOX_TOKEN_SECRET="<token-secret>"

SOURCE_VMID=118 \
NEW_VMID=130 \
NEW_NAME=ubuntu-2404-kube-v1.35.3 \
STORAGE=<your-storage> \
BRIDGE=<your-bridge> \
./build-via-api.sh
```

Under the hood:
1. Clone an existing cloud-init-capable template (`SOURCE_VMID`) into `NEW_VMID`.
2. Attach a cloud-init drive, inject an SSH key, set `ipconfig0=dhcp`.
3. Boot the VM and wait for qemu-guest-agent to report an IP.
4. Upload `bake-k8s-upgrade.sh` into the VM via `/agent/file-write`.
5. Run it via `/agent/exec` — pins `kubelet/kubeadm/kubectl`, pulls kubeadm images, runs `cloud-init clean`.
6. Poll a marker file (`/var/lib/k8s-bake-done`) via QGA until the bake finishes.
7. Shut down, detach the cloud-init drive, rename, convert to template.

Everything runs over HTTPS against the Proxmox API — no SSH, no root shell on the node.

---

## CAPMOX integration (v1alpha2)

```yaml
apiVersion: infrastructure.cluster.x-k8s.io/v1alpha2
kind: ProxmoxMachineTemplate
metadata:
  name: workload-cluster-workers
  namespace: default
spec:
  template:
    spec:
      sourceNode: "<proxmox-node-name>"
      templateID: 130                   # Must match VMID from the build
      full: true
      numCores: 2
      memoryMiB: 4096
      disks:
        bootVolume:
          disk: scsi0
          sizeGb: 20
      network:
        default:
          bridge: "<bridge-name>"
          model: "virtio"
```

Pin `KubeadmControlPlane.spec.version` and `MachineDeployment.spec.template.spec.version` to the Kubernetes patch baked into the template (e.g. `v1.35.3`). Skew between the template and the CAPI spec leads to confusing `kubelet` / `kubeadm` failures during node join.

---

## Smoke test without CAPMOX

Before wiring the template into a CAPI manifest, verify a clone boots and has the right bits.

```bash
ssh root@<proxmox-node>
qm clone 130 9999 --name k8s-smoketest --full
qm set 9999 --ipconfig0 ip=dhcp --ciuser ubuntu \
  --sshkeys ~/.ssh/authorized_keys.pub
qm start 9999
qm guest cmd 9999 network-get-interfaces
# SSH to the reported IP as ubuntu, then verify:
#   kubeadm version                 -> v1.35.3
#   kubectl version --client        -> v1.35.3
#   systemctl is-active containerd kubelet
#   apt-mark showhold | grep kube   -> kubelet kubeadm kubectl all held
qm stop 9999 && qm destroy 9999 --purge
```

If any of those fail, see Troubleshooting.

---

## Bumping to a new Kubernetes version

1. Update `K8S_VERSION` (e.g. `1.35.4-1.1`); keep `K8S_MINOR=v1.35` for patch bumps.
2. Pick a fresh `VMID` *or* destroy the old template: `qm destroy <old-vmid> --purge`.
3. Re-run whichever build path you use.
4. Update `templateID` in any `ProxmoxMachineTemplate` that should adopt the new image.
5. CAPMOX does **not** auto-rotate existing machines when the template changes. Trigger a rollout by bumping `spec.version` on the `KubeadmControlPlane` / `MachineDeployment`, or by scaling down and back up.

For a minor bump (e.g. `1.35 → 1.36`), also change `K8S_MINOR` — `pkgs.k8s.io` uses one repo URL per minor.

---

## Troubleshooting

**Cloud image download slow / fails:** pre-download once to `WORK_DIR` and point `CLOUD_IMG_URL` at a local HTTP server or `file://` URL.

**qemu-guest-agent never reports an IP (API path):** confirm the source template has QGA installed *and* the Proxmox VM config has `agent: 1`. Cloning from a template that never had QGA baked in gives you nothing to talk to.

**`apt install kubelet=1.35.3-1.1` fails with "no candidate":** the `pkgs.k8s.io` repo for that minor may not have that patch yet. Check `https://pkgs.k8s.io/core:/stable:/<K8S_MINOR>/deb/Packages` to see what's published.

**Node joins but `kubelet` stays `Activating (auto-restart)`:** kernel modules aren't loading in the clone. Confirm `/etc/modules-load.d/k8s.conf` survives in the image — some cloud-init configs wipe `/etc/modules-load.d/`.

**`kubeadm config images pull` fails during bake:** the VM's network isn't up or DNS isn't resolving. Inspect with `qm guest cmd <vmid> exec '{"path":"/usr/bin/ip","arg":["a"]}'`.

**Template clones boot with the same SSH host keys:** the `machine-id` / host-key cleanup step didn't run. Double-check the end of the bake script and that `cloud-init clean --logs` fires before shutdown.

**Air-gapped:** mirror Kubernetes apt packages to an internal Debian repo, mirror `registry.k8s.io` images to an internal OCI registry, point `CLOUD_IMG_URL` at a local mirror, and override the kubeadm `imageRepository` in your `KubeadmConfigSpec`.

---

## Layout

```
skills/proxmox-k8s-template/
├── README.md                    # You are here
├── build-template.sh            # Path 1 — bash on node
├── ansible/
│   ├── inventory.yml
│   └── playbook.yml             # Path 2 — Ansible
└── api/
    ├── build-via-api.sh         # Path 3 — API orchestrator
    └── bake-k8s-upgrade.sh      # In-VM bake script, uploaded + run via QGA
```

---

## Suggested improvements (roadmap)

These aren't blockers — the three paths work as-is. But here's what I'd add next, in rough priority order.

**1. Unified wrapper / Makefile.**
A single entry point that dispatches to the right path: `make template VMID=130 K8S_VERSION=1.35.3-1.1 PATH=bash`. Reduces "which script did I use last time" friction and makes CI wrapping trivial.

**2. Image checksum pinning.**
`CLOUD_IMG_URL` changes under you. Download the Ubuntu `SHA256SUMS` alongside the image, verify, and fail the build if the checksum doesn't match a pinned value in the script. One extra step, removes a whole class of supply-chain risk.

**3. Post-build validation.**
Auto-clone the just-built template, boot it, SSH or QGA in, and assert: `kubeadm version == K8S_VERSION`, `systemctl is-active containerd kubelet == active`, and `apt-mark showhold` contains all three kube binaries. Exit non-zero if any assertion fails. Saves hours of "it built, but…" debugging.

**4. Idempotence + resume.**
If the build dies mid-way (download timeout, network blip, node reboot), current behavior leaves a half-built VM at `VMID`. Add a pre-flight check: if `VMID` exists, error out unless `--force` (destroys first) or `--resume` (picks up where it left off). Critical for CI loops.

**5. Template metadata stamped on the VM.**
`qm set <VMID> --description "<yaml>"` with K8s version, Ubuntu release, build date, source cloud image checksum, container runtime version. `qm list` and the Proxmox UI become self-documenting. Parse it back in the post-build validation step.

**6. Least-privilege API token recipe in-tree.**
Ship a `pveum` one-liner (the one in Prerequisites above) as an actual script `scripts/setup-api-token.sh`. Makes it trivial for new users to stand up a scoped token without hunting through Proxmox docs.

**7. Multi-node replication.**
Templates are per-Proxmox-node. For a multi-node cluster where you want to clone from any node, the template needs to exist everywhere. Add a `STORAGE_TARGETS=node1:storageA,node2:storageB,...` option that replicates the template post-build using `qm move_disk` or `pvesm export/import`.

**8. Distribution parameter (upstream / k3s / RKE2).**
`K8S_DISTRO=upstream` is the current default. A `k3s` option (install via `curl -sfL https://get.k3s.io`) and an `rke2` option open this skill up to a much larger homelab audience.

**9. Separate build-time vs. runtime parameters.**
Build-time (disk size, baked K8s version) belongs in the template; runtime (memory, cores, bridge) belongs in the `ProxmoxMachineTemplate`. The bash script currently conflates them. Split them and the template becomes a cleaner artifact.

**10. Ansible Molecule tests.**
The Ansible path especially benefits from fixture-based tests so refactors don't silently break the role. `molecule test` against a local Proxmox or a mocked QGA.

**11. CI example.**
A reference GitHub Actions workflow that builds the template via the API path against a self-hosted Proxmox runner, with secrets wired through Actions variables. Gives adopters a copy-paste starting point.

**12. arm64 support.**
Most homelabs are amd64, but Proxmox on arm64 (e.g. Ampere, Raspberry Pi compute modules) is increasingly a thing. Pick the right Ubuntu cloud image by host arch. A few lines of code, meaningfully widens the audience.

---

## License and attribution

Specify your license of choice (MIT or Apache-2.0 are both fine for this kind of tooling). Contributions welcome — especially additional distributions (k3s, RKE2) and CI examples.
