---
name: proxmox-k8s-template
description: Build a Proxmox VM template for Kubernetes nodes (Ubuntu 24.04 + containerd + pinned kubelet/kubeadm/kubectl) that CAPMOX can clone as a `ProxmoxMachineTemplate` sourceNode/templateID. Use when the user asks to build a Kubernetes VM template on Proxmox, create a CAPI image, replace `kubernetes-sigs/image-builder` when it fails, bake a kubeadm image, or mentions they need a VM template for a `ProxmoxMachineTemplate`. Three build paths — bash-on-node, Ansible, API-only. Do NOT use for provisioning an actual cluster, upgrading a running node, or installing Cluster API itself.
license: Apache-2.0
---

# Proxmox Kubernetes Template Builder

Produces a ready-to-clone Proxmox VM template with Ubuntu 24.04 + containerd + pinned `kubelet` / `kubeadm` / `kubectl`, usable as a `sourceNode` / `templateID` in a CAPMOX `ProxmoxMachineTemplate`.

## When to invoke

- The user wants a new VM template for Kubernetes nodes on Proxmox
- `kubernetes-sigs/image-builder` is failing for them and they need an alternative
- They're adopting CAPMOX and need the template it clones from
- They're bumping Kubernetes patch versions and need a refreshed template

## When NOT to invoke

- Installing CAPI / CAPMOX on a management cluster — that's `clusterctl init`
- Provisioning an actual Kubernetes cluster — that's applying a `Cluster`/`ProxmoxCluster` manifest
- Upgrading a running node — rolling replacement via CAPI, not this skill
- Installing Harbor, Cilium, or other cluster addons — unrelated

## Inputs to gather from the user before executing

Do not proceed without all of these. Ask them one message at a time if they weren't provided:

1. **Target Proxmox node** (e.g. `homelab`)
2. **VMID for the template** (any unused VMID; default `130`)
3. **Kubernetes version** as an apt package string (e.g. `1.35.3-1.1`) plus the minor (e.g. `v1.35`)
4. **Storage pool** (e.g. `local-lvm`, `vmdisks`, NFS-backed pool)
5. **Network bridge** (e.g. `vmbr0`)
6. **Preferred build path**:
   - `bash` — requires SSH + root on the Proxmox node
   - `ansible` — requires an Ansible inventory that already reaches the node
   - `api` — requires only a Proxmox API token (plus an existing QGA-capable source template on the cluster — ask for its VMID)
7. **Cloud image URL** (optional; default Ubuntu 24.04 Noble)

If the user says "use whatever is easiest" and you know they have SSH access, pick `bash`. Otherwise pick `api`.

## Preconditions to verify

Before running the build:

- The chosen VMID does **not** already exist on the target node. Run `qm status <vmid>` (or the API equivalent). If it does, ask:
  > "VMID `<vmid>` is already in use on `<node>`. Destroy it with `qm destroy <vmid> --purge` and continue, or pick a different VMID?"
  Only destroy on explicit confirmation.
- The target Proxmox storage has at least `DISK_SIZE` (default 20 GB) free.
- For `api` path: `PROXMOX_URL`, `PROXMOX_TOKEN_ID`, `PROXMOX_TOKEN_SECRET` env vars are set.
- For `api` path: the `SOURCE_VMID` template has `agent: 1` set in its config (`qm config <source-vmid> | grep agent`).

## Execution

### Path 1 — Bash on the node

```bash
scp build-template.sh root@<node>:/root/
ssh root@<node> \
  VMID=<vmid> \
  K8S_VERSION=<version> \
  K8S_MINOR=<minor> \
  STORAGE=<storage> \
  BRIDGE=<bridge> \
  /root/build-template.sh
```

### Path 2 — Ansible

Edit `ansible/inventory.yml` setting the target host's vars (`vmid`, `k8s_version`, `storage`, `bridge`). Then:

```bash
ansible-playbook -i ansible/inventory.yml ansible/playbook.yml
```

### Path 3 — API-only

```bash
export PROXMOX_URL="https://<host>:8006"
export PROXMOX_TOKEN_ID="<token-id>"
export PROXMOX_TOKEN_SECRET="<token-secret>"

SOURCE_VMID=<source> \
NEW_VMID=<vmid> \
NEW_NAME=ubuntu-2404-kube-v<version> \
STORAGE=<storage> \
BRIDGE=<bridge> \
./api/build-via-api.sh
```

Stream stdout to the user during the build. The build takes 5–15 minutes depending on network speed; surface each phase ("downloading cloud image", "installing kubelet", "pulling kubeadm images", "cleaning up", "converting to template") so they know it hasn't hung.

## Post-build validation (always run)

Clone and boot a smoke-test VM, assert the critical bits:

```bash
qm clone <vmid> 9999 --name k8s-smoketest --full
qm set 9999 --ipconfig0 ip=dhcp --ciuser ubuntu --sshkeys <user-pubkey>
qm start 9999
qm guest cmd 9999 network-get-interfaces    # wait until an IP appears
# SSH to the IP as ubuntu, then:
kubeadm version                             # must match <version>
kubectl version --client                    # must match <version>
systemctl is-active containerd kubelet      # both must be 'active'
apt-mark showhold | grep -E '^kube(let|adm|ctl)'   # all three must be held
qm stop 9999 && qm destroy 9999 --purge
```

If any assertion fails, mark the template as broken and report the specific failure. Do not tell the user "template ready" until validation passes.

## Always emit the CAPMOX wiring snippet

After a successful build, always show the user this YAML so they can paste it into a cluster manifest:

```yaml
apiVersion: infrastructure.cluster.x-k8s.io/v1alpha2
kind: ProxmoxMachineTemplate
metadata:
  name: <cluster-name>-workers
spec:
  template:
    spec:
      sourceNode: "<node>"
      templateID: <vmid>
      full: true
      numCores: 2
      memoryMiB: 4096
      disks:
        bootVolume:
          disk: scsi0
          sizeGb: 20
      network:
        default:
          bridge: "<bridge>"
          model: virtio
```

Remind them:
- `KubeadmControlPlane.spec.version` and `MachineDeployment.spec.template.spec.version` **must** match the baked K8s version exactly (e.g. `v1.35.3`)
- Version skew between the template and the CAPI spec causes `kubelet`/`kubeadm` errors during join that are easy to misdiagnose

## Common failures and their fixes

| Symptom | Cause | Fix |
|---|---|---|
| `apt install kubelet=<version>` → `no installation candidate` | `pkgs.k8s.io` for that minor doesn't have that patch yet | Check `https://pkgs.k8s.io/core:/stable:/<K8S_MINOR>/deb/Packages`; pick a published patch |
| Cloud image download slow / fails | Upstream bandwidth | Pre-cache image in `WORK_DIR`, override `CLOUD_IMG_URL` to `file://...` or local HTTP |
| QGA never reports IP (API path) | Source template lacks `agent: 1` or QGA not installed inside | Use a different source template, or add QGA manually once and re-template |
| `kubelet` stays `Activating (auto-restart)` in a clone | Kernel modules (`overlay`, `br_netfilter`) not loading at boot | Check `/etc/modules-load.d/k8s.conf` survived into the image; some cloud-inits wipe it |
| `kubeadm config images pull` fails during bake | VM network / DNS not up | Inspect with `qm guest cmd <vmid> exec '{"path":"/usr/bin/ip","arg":["a"]}'` |
| Clones boot with identical SSH host keys | `machine-id` / host-key cleanup didn't run | Re-check the end of the bake script fires `cloud-init clean --logs` before shutdown |

For anything else: read `README.md` in this skill directory for the full troubleshooting catalogue.

## Bumping to a new Kubernetes version

When the user asks to bump the K8s version:

1. Update `K8S_VERSION` (e.g. `1.35.4-1.1`); keep `K8S_MINOR` the same for patch bumps
2. Ask: "Pick a fresh VMID for the new template, or destroy the old one at `<vmid>`?"
3. Re-run the chosen build path
4. Emit the new CAPMOX snippet with updated `templateID`
5. Remind: CAPMOX doesn't auto-rotate existing machines. To pick up the new template, bump `spec.version` on `KubeadmControlPlane` / `MachineDeployment` and let CAPI roll.

For minor bumps (`1.35 → 1.36`), also change `K8S_MINOR` — `pkgs.k8s.io` uses one repo URL per minor.

## Safety stance

- **Read-only by default.** Any `qm destroy` requires explicit user confirmation.
- **No silent overwrites.** If a target VMID exists, stop and ask.
- **No committed secrets.** Never embed the Proxmox token in a file the user might commit to git. Use env vars or interactive prompts.

## Assets in this skill directory

- `build-template.sh` — Path 1 entry point
- `ansible/playbook.yml` + `ansible/inventory.yml` — Path 2
- `api/build-via-api.sh` + `api/bake-k8s-upgrade.sh` — Path 3
- `README.md` — full human-readable context, prerequisites, troubleshooting, and a roadmap of improvements
