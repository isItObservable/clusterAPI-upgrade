---
name: proxmox-ip-scan
description: Scan a homelab /24 for free IPv4 addresses and carve them into the VIP, node-pool, MetalLB, and DHCP ranges that cluster-manifest-render consumes — writing only clusters/<name>/values.env.
inputs:
  - A LAN interface and CIDR to scan (root or cap_net_raw for arp-scan)
  - Optional DHCP lease file and Proxmox host for richer "observed" data
outputs:
  - The IP keys in clusters/<name>/values.env (merged or written)
preconditions:
  - arp-scan on PATH (or --fixture for offline runs)
  - clusters/<name>/ is where values.env should live
---

# proxmox-ip-scan

The first step of standing up a workload cluster: figure out which IPv4
addresses on your LAN are actually free, then slice them into the four roles
Cluster API + CAPMOX need — and write them in the exact lowercase keys that
`cluster-manifest-render` reads. No hand-counting a spreadsheet of who-owns-what.

```
proxmox-ip-scan  →  clusters/<name>/values.env  →  cluster-manifest-render  →  manifests
```

---

## Why a scan at all

Four roles share one subnet and must never collide:

| Role | Key(s) | Purpose |
|---|---|---|
| **VIP** | `vip` | kube-vip control-plane endpoint (single IP) |
| **Node pool** | `node_pool_start/end` | static addresses CAPMOX assigns to machines |
| **MetalLB pool** | `metallb_pool_start/end` | LoadBalancer Service addresses |
| **DHCP reserve** | `dhcp_reserve_start/end` | left to your router's DHCP |

In a homelab the same `/24` is usually carrying your NAS, a router, a couple of
Proxmox nodes, some always-on VMs, and a DHCP range. Picking cluster IPs by eye
is how you end up with a VIP that answers ARP for two machines. This skill
*observes* what's live and carves the cluster ranges out of what's left, leaving
gaps so the pools can grow later without renumbering.

---

## How "free" is computed

```
free = all_hosts_in_cidr
        − arp-scan live hosts
        − DHCP leases (dhcpd / dnsmasq)
        − Proxmox VM IPs (optional, via qm guest agent over SSH)
        − gateway (.1)
        − a supplied DHCP range
```

Then the free set is sorted and carved in order: VIP, a gap, the node pool, a
gap, the MetalLB pool, a gap, the DHCP envelope. The carve is re-validated
against the same disjoint / gap / MetalLB≥32 invariants the renderer enforces,
so anything this skill writes will pass `cluster-manifest-render` unchanged.

---

## Usage

```bash
# Real scan (needs root for arp-scan):
sudo ./scripts/scan.sh \
  --cluster homelab-01 \
  --iface vmbr0 \
  --cidr 192.168.1.0/24 \
  --vip-floor 192.168.1.30 \
  --dhcp-start 192.168.1.100 --dhcp-end 192.168.1.199

# Preview only — write nothing:
sudo ./scripts/scan.sh ... --dry-run

# Offline carve from fixtures (no LAN, no root):
./scripts/scan.sh \
  --cluster homelab-fixture \
  --iface vmbr0 --cidr 192.168.1.0/24 \
  --vip-floor 192.168.1.30 \
  --dhcp-start 192.168.1.100 --dhcp-end 192.168.1.199 \
  --fixture ./tests/fixtures --dry-run
```

### Pin vs. auto-pick the VIP

- `--vip 192.168.1.30` forces that exact address (and fails if it isn't free).
- `--vip-floor 192.168.1.30` lets the scan pick the first free address at or
  above the floor — handy when you don't care which IP, just that it's high
  enough to be out of the busy low range.

### Merge vs. overwrite

If `values.env` already exists, the default is a **merge**: only the eight IP
keys are replaced, every other key (CPU, memory, image, replicas…) is kept.
Pass `--force` to overwrite the whole file from scratch.

---

## Sizing the pools

| Flag | Default | Notes |
|---|---|---|
| `--worker-count` | 8 | Static IPs for the node pool. Size it for your max worker count plus headroom. |
| `--metallb-count` | 40 | LoadBalancer Service pool. **Hard floor of 32** — a smaller pool is almost always a mistake and the script refuses it. |

The DHCP range isn't sized by this skill — you tell it the router's range with
`--dhcp-start/--dhcp-end`. If you omit them, the script emits a placeholder
envelope above the MetalLB pool and warns you to confirm it against the router.

---

## Proxmox VM discovery (optional)

`arp-scan` only sees hosts that answer ARP *right now*. A powered-off VM with a
static IP won't show up. If you point `--proxmox-host` at a node running `qm`,
the scan also asks each VM's guest agent for its addresses over SSH and folds
those into the observed set — so a temporarily-down VM's IP isn't handed out to
the new cluster.

This is best-effort: it needs the guest agent installed and SSH reachable, and
it silently skips VMs that don't answer.

---

## Testing

Fixture-based, no LAN and no root:

```bash
./tests/run-tests.sh
```

Covers: the happy-path carve (VIP avoids observed hosts, MetalLB ≥ 32, DHCP
start honored), rejection of `--metallb-count < 32`, and an explicit `--vip`
being pinned. The fixtures stub `arp-scan`, `dhcpd.leases`, and the Proxmox VM
IP list so the carve logic runs deterministically.

---

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| Exit 30, "must run as root" | `arp-scan` needs raw sockets | `sudo`, grant `cap_net_raw`, or use `--fixture` for an offline carve. |
| Exit 31, "only N free IPs" | Subnet too crowded for the requested pools | Shrink `--worker-count`/`--metallb-count`, or free up addresses. |
| Exit 32, "interface not found" | `--iface` typo or wrong host | Check `ip -o link` for the right bridge name (often `vmbr0`). |
| Exit 33, gap/overlap/pool-size | Carve couldn't satisfy invariants | Usually fragmentation — free a contiguous block, or lower the counts. |
| VIP landed somewhere unexpected | No `--vip`/`--vip-floor` given | Pin it, or set a floor so it isn't picked from the low range. |
