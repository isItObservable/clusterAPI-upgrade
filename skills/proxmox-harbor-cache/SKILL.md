---
name: proxmox-harbor-cache
description: Set up Harbor as a standalone registry on a dedicated Proxmox VM (outside any Kubernetes cluster) — pull-through cache for `docker.io` and private registry for homelab-built images. Use when the user asks to set up Harbor on Proxmox, create a homelab image cache, move Harbor off a management cluster, replace an in-cluster registry, reduce Docker Hub rate-limit hits, or mentions `containerd` registry mirrors that need somewhere durable to point at. Emits the modern `containerd` `hosts.d` drop-in snippet for wiring workload clusters. Do NOT use for Harbor installs inside Kubernetes (use the Helm chart) or Harbor-to-Harbor data migrations.
license: Apache-2.0
---

# Standalone Harbor on a Proxmox VM

Stands up Harbor on its own Proxmox VM, decoupled from any Kubernetes cluster. Survives cluster rebuilds, migrations, and teardowns — which is the whole point.

## When to invoke

- User runs Harbor inside a management cluster and is about to migrate / decommission that cluster
- User starting a homelab and wants a sensible caching registry from day one
- User hitting Docker Hub rate limits and wants a local proxy cache
- User wants to reduce coupling between CAPI cluster lifecycles and image-pull availability
- User references `containerd` registry mirrors pointing at a cluster IP that's going away

## When NOT to invoke

- Installing Harbor **inside** Kubernetes — that's the Helm chart path (`helm install harbor harbor/harbor`)
- Migrating Harbor **between two already-running** Harbor instances — this skill stands up a new one
- Setting up a simple registry mirror without Harbor — that's plain `docker registry` or `distribution`, not Harbor

## Inputs to gather

Ask for each before executing:

1. **Target Proxmox node** for the VM (e.g. `homelab`)
2. **VMID** (default `200`)
3. **Static IP** for the VM — must be outside every CAPI IPAM pool
4. **Gateway** and subnet prefix (e.g. `10.0.0.1/24`)
5. **Storage choice for registry data**:
   - local disk (ask for size — default 200 GB)
   - NFS — ask for `<nfs-server>:<path>`
6. **Harbor access scheme**: HTTP on port 80 (homelab default) or HTTPS on 443 (needs a cert path)
7. **List of Kubernetes clusters** that will pull through this Harbor — used to create one robot account per cluster
8. **Harbor admin password** — ask the user to provide one. Don't invent it. Suggest they put it in a password manager.

## Preconditions

- The chosen VMID is free on the Proxmox node
- The chosen IP is not already in use (have the user confirm — running `ping -c1 <ip>` from anywhere on the LAN should fail)
- If using NFS: the share is exported and writable by the VM's UID

## Execution

### Step 1 — Create the VM

```bash
qm create <vmid> \
  --name harbor-proxmox \
  --memory 8192 --cores 4 \
  --net0 virtio,bridge=<bridge> \
  --scsihw virtio-scsi-single \
  --scsi0 <storage>:20,format=raw \
  --scsi1 <storage>:<data-size>,format=raw \
  --ide2 <storage>:cloudinit \
  --boot c --bootdisk scsi0 \
  --agent enabled=1

# Import Ubuntu 24.04 cloud image as the boot disk (path depends on where it lives),
# then attach cloud-init:
qm set <vmid> \
  --ipconfig0 ip=<ip>/<prefix>,gw=<gw> \
  --ciuser ubuntu \
  --sshkeys <user-pubkey-path>

qm start <vmid>
```

Wait for QGA to report an IP, then SSH in as `ubuntu`.

### Step 2 — (If NFS) mount the share at `/data`

```bash
sudo apt update && sudo apt install -y nfs-common
sudo mkdir -p /data
echo "<nfs-server>:<nfs-path>  /data  nfs  defaults,_netdev  0  0" | sudo tee -a /etc/fstab
sudo mount -a
df /data   # verify
```

### Step 3 — Install Docker + Harbor

```bash
curl -fsSL https://get.docker.com | sh
sudo usermod -aG docker ubuntu

# Fetch latest stable from https://github.com/goharbor/harbor/releases
HARBOR_VERSION=v2.11.0
curl -LO "https://github.com/goharbor/harbor/releases/download/${HARBOR_VERSION}/harbor-offline-installer-${HARBOR_VERSION}.tgz"
tar -xzf "harbor-offline-installer-${HARBOR_VERSION}.tgz"
cd harbor
cp harbor.yml.tmpl harbor.yml
```

Edit `harbor.yml` — set:

```yaml
hostname: <ip>
http:
  port: 80
# https: ... (leave commented for HTTP homelab setup)

harbor_admin_password: <user-provided>
data_volume: /data
database:
  password: <user-provided-pg-password>
```

Then:

```bash
sudo ./prepare
sudo ./install.sh
```

Confirm Harbor is up by curling `http://<ip>` — it should return the web UI HTML. Log in as `admin`.

### Step 4 — Configure the proxy cache for docker.io

Either via the UI or the API. Via API:

```bash
ADMIN_PASS=<password>
HARBOR=http://<ip>

# Create the Docker Hub endpoint
curl -u "admin:${ADMIN_PASS}" -X POST "${HARBOR}/api/v2.0/registries" \
  -H 'Content-Type: application/json' \
  -d '{"name":"dockerhub-proxy","type":"docker-hub","url":"https://hub.docker.com"}'

# Create the proxy-cache project
REG_ID=$(curl -s -u "admin:${ADMIN_PASS}" "${HARBOR}/api/v2.0/registries?name=dockerhub-proxy" | jq -r '.[0].id')
curl -u "admin:${ADMIN_PASS}" -X POST "${HARBOR}/api/v2.0/projects" \
  -H 'Content-Type: application/json' \
  -d "{\"project_name\":\"docker\",\"public\":true,\"registry_id\":${REG_ID}}"
```

### Step 5 — Create per-cluster robot accounts

For each cluster in the user's list (e.g. `mgmt`, `workload1`, `workload2`):

```bash
CLUSTER=<cluster-name>
curl -u "admin:${ADMIN_PASS}" -X POST "${HARBOR}/api/v2.0/robots" \
  -H 'Content-Type: application/json' \
  -d "{
    \"name\": \"${CLUSTER}-puller\",
    \"level\": \"project\",
    \"duration\": -1,
    \"permissions\": [{
      \"kind\": \"project\",
      \"namespace\": \"docker\",
      \"access\": [{\"resource\":\"repository\",\"action\":\"pull\"}]
    }]
  }"
```

The response contains a `secret` field — show this to the user once. They **must** save it. The account name in containerd config will be `robot$docker+<CLUSTER>-puller` (with the dollar sign — mandatory).

## Always emit the containerd `hosts.d` snippet after setup

When Harbor is up, always emit this YAML so the user can paste it into every `KubeadmControlPlane.spec.kubeadmConfigSpec.files` and `KubeadmConfigTemplate.spec.template.spec.files`:

```yaml
- path: /etc/containerd/config-hosts-dir.toml
  owner: root:root
  permissions: "0644"
  content: |
    [plugins."io.containerd.grpc.v1.cri".registry]
      config_path = "/etc/containerd/certs.d"

- path: /etc/containerd/certs.d/docker.io/hosts.toml
  owner: root:root
  permissions: "0644"
  content: |
    server = "https://docker.io"

    [host."http://<HARBOR_IP>/v2/docker"]
      capabilities = ["pull", "resolve"]
      override_path = true
      skip_verify = true

- path: /etc/containerd/certs.d/<HARBOR_IP>/hosts.toml
  owner: root:root
  permissions: "0644"
  content: |
    server = "http://<HARBOR_IP>"

    [host."http://<HARBOR_IP>"]
      capabilities = ["pull", "resolve", "push"]
      skip_verify = true
```

Plus one `preKubeadmCommand` to stitch it in:

```yaml
preKubeadmCommands:
  - |
    cat /etc/containerd/config-hosts-dir.toml >> /etc/containerd/config.toml
    systemctl restart containerd
```

Substitute `<HARBOR_IP>` with the actual VM IP. Do **not** patch `/etc/containerd/config.toml` with `sed` — the `hosts.d` pattern is additive, per-registry, and correct.

## Validate

From any workload cluster where the manifest has been applied, run:

```bash
kubectl run test-pull --rm -it --image=<HARBOR_IP>/docker/library/alpine:latest \
  --restart=Never -- /bin/sh
```

If it pulls and gives a shell, the cache works. Confirm in Harbor UI → Project `docker` → Repositories — a cached manifest for `library/alpine` should appear.

If the pull fails:
1. From the node, `crictl pull <HARBOR_IP>/docker/library/alpine:latest` — check stderr
2. `cat /etc/containerd/config.toml | tail -5` — verify `config_path = "/etc/containerd/certs.d"` is there
3. `ls /etc/containerd/certs.d/` — verify the drop-in files exist
4. `systemctl status containerd` — must be `active (running)` and have been restarted after config changes

## Common failures and their fixes

| Symptom | Cause | Fix |
|---|---|---|
| `401 Unauthorized` on pull | Robot account format wrong | Must be `robot$<project>+<name>` with the dollar sign (case-sensitive) |
| `x509` / TLS errors | Scheme mismatch | `server =` and `[host."..."]` lines must agree on `http://` vs `https://` |
| Stale proxy-cache image | Harbor caches by tag | Pin tags in CAPI manifests; tune project retention policy |
| `413 Request Entity Too Large` on push | nginx size limit | Edit `common/config/nginx/nginx.conf`, bump `client_max_body_size`, re-run `./prepare && ./install.sh` |
| Harbor containers crashloop after reboot | NFS mount race | Confirm `_netdev` in `/etc/fstab`; add `After=remote-fs.target` to `docker.service` |
| `No space left on device` | `data_volume` full | Run Harbor garbage collection via UI: Administration → Garbage Collection → Run |

## Safety stance

- **Never commit the admin password, robot secrets, or PostgreSQL password** to git. Keep `harbor.yml` in version control with `<REDACTED>` placeholders, render real values at deploy time.
- **Never patch `config.toml` with `sed` or regex.** Use the `hosts.d` drop-in format.
- **Never tell the user "it works" without running the validation pull.** Assume broken until proven.

## Migration from an existing in-cluster Harbor

Only if the user asks for this specifically:

1. Stand up the new VM-based Harbor first, on a different IP
2. In the old Harbor, scale the deployment to zero (don't delete)
3. `rsync -a <old-harbor-data>/ /data/` on the new VM
4. `kubectl exec harbor-database-0 -- pg_dumpall -U postgres > harbor.sql` on the old cluster
5. On the new VM: `cat harbor.sql | docker exec -i harbor-db psql -U postgres`
6. Restart the new Harbor, verify projects + robot accounts came across
7. Repoint one workload cluster's containerd at the new Harbor, roll a node, verify pull
8. Only then repoint the rest and delete the old Harbor

## Assets in this skill directory

- `README.md` — full human-readable walkthrough, prerequisites, troubleshooting catalogue, roadmap
- (Future) `harbor.yml.example`, `setup-vm.sh`, `hosts.d/` drop-in templates — not yet authored

Refer to `README.md` for additional context that isn't critical to execution but is useful for understanding decisions (e.g. VM vs LXC trade-offs, HTTPS upgrade path, observability recommendations).
