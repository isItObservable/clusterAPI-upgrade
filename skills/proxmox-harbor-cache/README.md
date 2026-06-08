---
name: proxmox-harbor-cache
description: Standalone Harbor registry on a dedicated Proxmox VM — serves as a pull-through cache for docker.io and as a private registry for homelab-built images. Decoupled from every Kubernetes cluster, so cluster lifecycles (upgrades, migrations, teardowns) don't affect registry availability.
inputs:
  - A Proxmox node with ~8 GB RAM, 4 vCPU, and ~250 GB of disk budget (or NFS mount for data)
  - A static IP on your management subnet
  - Optional: NFS share (e.g. TrueNAS) for persistent registry storage
outputs:
  - Harbor reachable at http(s)://<ip>:<port>
  - A proxy-cache project for docker.io (speeds pulls, reduces rate-limit exposure)
  - Per-cluster robot accounts for workload clusters to authenticate against
preconditions:
  - Ubuntu 24.04 cloud-init-capable template (or another OS Harbor supports)
  - Outbound internet from the VM (pulls from docker.io and Harbor release downloads)
---

# Standalone Harbor on Proxmox

A pragmatic setup for a homelab pull-through cache + private registry, running on a dedicated Proxmox VM **outside** any Kubernetes cluster. Survives cluster rebuilds, cluster upgrades, and CAPMOX migrations.

---

## Why standalone?

If Harbor runs inside a Kubernetes cluster — management or workload — that cluster becomes load-bearing for *every other cluster's* image pulls. When you upgrade, migrate, or rebuild that cluster, every workload's `kubelet` starts failing `ImagePull` until Harbor is back. In a homelab the chicken-and-egg is painful; during a CAPMOX migration it's actively dangerous.

Running Harbor as a standalone VM removes the dependency. The management cluster can be torn down and rebuilt without Harbor noticing.

---

## VM vs LXC

**VM** is recommended. Harbor uses Docker internally. Running Docker inside an unprivileged Proxmox LXC requires extra nesting + keyctl + cgroup config and is fragile on upgrades. A lean 4-vCPU / 8-GB-RAM VM is cheap and boring.

If you insist on LXC, use a privileged container with `features: nesting=1,keyctl=1` and expect to troubleshoot Docker's storage driver interacting with the host's.

---

## Prerequisites

| Thing | Value |
|---|---|
| Proxmox node | Any with ~8 GB RAM and ~250 GB disk budget (or boot + NFS) |
| VM specs | 4 vCPU, 8 GB RAM, 20 GB boot, 200 GB data (or NFS mount) |
| OS | Ubuntu 24.04 cloud image |
| IP | Static — pick one **outside** all your CAPI cluster IPAM pools |
| Network | bridge into your management subnet |
| Ports | 80 (HTTP) or 443 (HTTPS) — plus 4443 if you enable Notary |

Reserve the IP in your DHCP server / router or set it statically via cloud-init.

---

## VM creation

### Option A — manual `qm` on the Proxmox node

```bash
# On a Proxmox node as root
qm create 200 \
  --name harbor-proxmox \
  --memory 8192 --cores 4 \
  --net0 virtio,bridge=vmbr0 \
  --scsihw virtio-scsi-single \
  --scsi0 local-lvm:20,format=raw \
  --scsi1 local-lvm:200,format=raw \
  --ide2 local-lvm:cloudinit \
  --boot c --bootdisk scsi0 \
  --agent enabled=1

# Import Ubuntu 24.04 cloud image (adjust path)
qm importdisk 200 /var/lib/vz/template/qcow/noble-server-cloudimg-amd64.img local-lvm
qm set 200 --scsi0 local-lvm:vm-200-disk-1,format=raw
qm resize 200 scsi0 20G

# Cloud-init config
qm set 200 \
  --ipconfig0 ip=10.0.0.10/24,gw=10.0.0.1 \
  --ciuser ubuntu \
  --sshkeys ~/.ssh/authorized_keys.pub

qm start 200
```

### Option B — clone from the `proxmox-k8s-template` skill's template

You can reuse the Ubuntu template built by the `proxmox-k8s-template` skill (trim the kubelet/kubeadm install — you don't need them here). Clone as VMID 200, adjust cloud-init IP, done.

---

## Data storage — local disk vs NFS

| Option | When it fits |
|---|---|
| **Local disk (200 GB)** on `/data` | Small homelab, low image churn, single Proxmox node. Back up via Proxmox vzdump to your NAS. |
| **NFS from TrueNAS** on `/data` | You already have TrueNAS. Centralizes registry storage with the rest of your NAS-hosted data. Lets you recreate the VM (or move it between Proxmox nodes) without losing data. **Recommended for homelab.** |

Mount the NFS share at `/data` inside the VM:

```bash
# On the Harbor VM
sudo apt update && sudo apt install -y nfs-common
sudo mkdir -p /data
echo "10.0.0.5:/mnt/tank/harbor  /data  nfs  defaults,_netdev  0  0" | sudo tee -a /etc/fstab
sudo mount -a
```

(Replace `10.0.0.5:/mnt/tank/harbor` with your actual NFS export path.)

---

## Install Docker + Harbor

```bash
# On the Harbor VM
curl -fsSL https://get.docker.com | sh
sudo usermod -aG docker ubuntu
# log out / back in, or: newgrp docker

# Pull Harbor — pick the latest stable from https://github.com/goharbor/harbor/releases
HARBOR_VERSION=v2.11.0
curl -LO "https://github.com/goharbor/harbor/releases/download/${HARBOR_VERSION}/harbor-offline-installer-${HARBOR_VERSION}.tgz"
tar -xzf "harbor-offline-installer-${HARBOR_VERSION}.tgz"
cd harbor
cp harbor.yml.tmpl harbor.yml
```

Edit `harbor.yml` — at minimum:

```yaml
hostname: 10.0.0.10            # Harbor VM's IP or DNS name

http:
  port: 80
# https:                       # Uncomment + configure when you add a cert
#   port: 443
#   certificate: /etc/harbor/cert.pem
#   private_key: /etc/harbor/key.pem

harbor_admin_password: <pick-a-strong-one>

data_volume: /data             # NFS mount point (or local path)

database:
  password: <strong-postgres-password>

# Leave the rest as defaults for homelab.
```

Then install:

```bash
sudo ./prepare
sudo ./install.sh
```

Harbor comes up on port 80. Log in at `http://10.0.0.10` with `admin` + the password you set.

---

## Configure the proxy cache for docker.io

In the Harbor UI:

1. **Registries** → **New Endpoint**
   - Provider: `Docker Hub`
   - Name: `dockerhub-proxy`
   - Endpoint URL: `https://hub.docker.com`
   - (anonymous access is fine; authenticated gives you Docker Hub's higher rate limits)
2. **Projects** → **New Project**
   - Name: `docker` (keep it short — it's in every image URL)
   - Access: `Public` (simplest for homelab — anyone on your LAN can pull)
   - Proxy Cache: **enabled**, Target Registry: `dockerhub-proxy`
3. Save.

Now `docker pull 10.0.0.10/docker/library/nginx:latest` (or any library image) transparently caches from Docker Hub on first pull.

---

## Per-cluster robot accounts (the right pattern)

Even if the `docker` project is public-read, **push** requires auth. And if you later add private projects, you want per-cluster credentials so you can revoke one without affecting others.

For each Kubernetes cluster you'll run:

1. In Harbor UI → `docker` project → **Robot Accounts** → **New Robot Account**
2. Name: `<cluster-name>-puller` — e.g. `mgmt-puller`, `workload1-puller`
3. Expiration: `Never` (homelab) or `1 year` (everything else, with a rotation reminder)
4. Permissions: `pull` on this project (add `push` only where needed)
5. **Copy the secret** — it's shown once. Stash it in a password manager or a Kubernetes Secret.

The rendered account name looks like: `robot$docker+mgmt-puller`. That dollar-sign prefix is mandatory; missing it is the #1 auth failure mode.

---

## Wire workload clusters — the modern `hosts.d` pattern

**Don't** patch `/etc/containerd/config.toml` with `sed` like the old v0.7 manifests did. Use containerd's [registry `hosts.d` drop-in format](https://github.com/containerd/containerd/blob/main/docs/hosts.md) — additive, per-registry, easy to rotate.

In each cluster's `KubeadmControlPlane.spec.kubeadmConfigSpec.files` (and the same for `KubeadmConfigTemplate` workers):

```yaml
# One-time: tell containerd to look in /etc/containerd/certs.d
- path: /etc/containerd/config-hosts-dir.toml
  owner: root:root
  permissions: "0644"
  content: |
    [plugins."io.containerd.grpc.v1.cri".registry]
      config_path = "/etc/containerd/certs.d"

# Per-registry drop-in for docker.io, mirrored through Harbor
- path: /etc/containerd/certs.d/docker.io/hosts.toml
  owner: root:root
  permissions: "0644"
  content: |
    server = "https://docker.io"

    [host."http://10.0.0.10/v2/docker"]
      capabilities = ["pull", "resolve"]
      override_path = true
      skip_verify = true

# Optional: direct access to Harbor for private images published to it
- path: /etc/containerd/certs.d/10.0.0.10/hosts.toml
  owner: root:root
  permissions: "0644"
  content: |
    server = "http://10.0.0.10"

    [host."http://10.0.0.10"]
      capabilities = ["pull", "resolve", "push"]
      skip_verify = true
```

And one `preKubeadmCommand` to stitch it in:

```yaml
preKubeadmCommands:
  - |
    # Enable hosts.d drop-in style
    cat /etc/containerd/config-hosts-dir.toml >> /etc/containerd/config.toml
    systemctl restart containerd
```

That's it. Adding another mirror later = drop another `hosts.toml` file. Revoking one = delete the file. Rotating creds = edit one file.

### If you need authenticated pulls

Add the robot credentials via a Secret + a cloud-init file write at manifest-generation time (envsubst / kustomize / CAPI ClusterClass variable). Keep them out of the manifest itself — never commit them to git.

For homelab, a public `docker` proxy-cache project usually obviates the need for pull auth entirely. Private projects are where you authenticate.

---

## Backup

Three things to back up, in priority order:

1. **Harbor's data directory** (VM's `/data`)
   - If NFS on TrueNAS: snapshots + `zrepl` / `rsync` replication to another host
   - If local: Proxmox `vzdump` job nightly to NFS
2. **Harbor's PostgreSQL database**
   - Covered by whole-VM backup, but a separate `pg_dumpall` gives you fine-grained restore:
     ```bash
     docker exec -t harbor-db pg_dumpall -U postgres > /data/backup/harbor-$(date +%F).sql
     ```
   - Schedule via `cron` or `systemd` timer.
3. **`harbor.yml`** — commit to a private git repo (without the plaintext admin password; template it).

Restoring: recreate the VM, restore `/data`, run `./install.sh`, Harbor picks up state.

---

## Migration from in-cluster Harbor

If you're migrating from a Harbor that used to run inside a CAPI management cluster:

1. **Stand up the new VM-based Harbor first** on a different IP and port.
2. Stop the old Harbor (scale its deployment to 0 — don't delete yet).
3. Copy the registry data directory: `rsync -a old-harbor-data/ /data/`
4. Dump and restore PostgreSQL:
   ```bash
   # On old k8s: kubectl exec harbor-database-0 -- pg_dumpall -U postgres > harbor.sql
   # On new VM:
   cat harbor.sql | docker exec -i harbor-db psql -U postgres
   ```
5. Restart new Harbor. Log in, verify projects + robot accounts came through.
6. Repoint one workload cluster at the new Harbor (update `hosts.toml`, roll a node).
7. Once verified, repoint the rest.
8. Only then: delete the old Harbor deployment and reclaim its VMs.

---

## Troubleshooting

**`401 Unauthorized` on pull:** robot account name format. Must be `robot$<project>+<name>` (with the dollar sign, *not* a colon or plus). Case-sensitive.

**`x509: certificate signed by unknown authority`:** scheme mismatch. Your `hosts.toml` says `http://` but containerd is trying HTTPS, or vice versa. Make the `server` and `[host."..."]` lines agree.

**Proxy cache serves a stale image:** Harbor caches by tag. If `latest` changes upstream and Harbor has it cached, you'll get the old one. Either pin tags in CAPI manifests (you should anyway) or tune **Retention Policies** per project.

**`413 Request Entity Too Large` on push:** Harbor's nginx frontend has size limits. Edit `common/config/nginx/nginx.conf`: bump `client_max_body_size` to e.g. `10G`, then re-run `./prepare && ./install.sh`.

**`No space left on device`:** `data_volume` is full. `df /data`. Extend the disk, or reclaim by running GC: Harbor UI → Administration → Garbage Collection → Run.

**Harbor's own containers crashlooping after host reboot:** almost always NFS mount timing. `/data` needs to be mounted *before* Docker starts. Confirm `_netdev` in `/etc/fstab`, or add a systemd drop-in for `docker.service`: `After=remote-fs.target`.

---

## Layout

```
skills/proxmox-harbor-cache/
├── README.md                       # You are here
├── harbor.yml.example              # (future) Templated harbor.yml
├── setup-vm.sh                     # (future) Scripted VM creation
└── hosts.d/
    ├── docker.io-hosts.toml        # (future) Example drop-in for docker.io
    └── harbor-direct-hosts.toml    # (future) Example drop-in for direct Harbor pulls
```

Currently only the README is authored. The other files are roadmap items — ready when someone wants to turn the manual steps into a one-command bootstrap.

---

## Suggested improvements (roadmap)

1. **Ansible / cloud-init playbook** that automates everything from `qm create` through `./install.sh` and the proxy-cache project creation via Harbor API. Pair with `proxmox-k8s-template` for a full-homelab bootstrap.
2. **HTTPS with a homelab CA.** Generate a CA once, import it into every workload cluster's trust store via `kubeadmConfigSpec.files`. Removes the `skip_verify = true` pattern everywhere.
3. **Scheduled GC + Retention.** Harbor grows without bound unless GC runs. Add a nightly cron that calls `POST /api/v2.0/system/gc/schedule`.
4. **Robot-account rotation helper.** A script that creates a new robot in Harbor, emits the corresponding `hosts.toml` drop-in + a CAPI-compatible Secret manifest. Makes rotation a one-command operation.
5. **Observability.** Harbor exposes Prometheus metrics on `/metrics`. Scrape and dashboard the cache hit rate, storage usage, and push/pull rate in Dynatrace / Grafana.
6. **Pull-through cache for `ghcr.io` and `quay.io`.** Docker Hub isn't the only upstream people hit rate limits on. Add a proxy-cache project per upstream registry.
7. **HA.** If Harbor ever becomes critical enough, run two VMs behind a simple HAProxy with shared NFS state. Probably overkill for homelab.

---

## License and attribution

Specify your license of choice (MIT or Apache-2.0 recommended). Contributions welcome.
