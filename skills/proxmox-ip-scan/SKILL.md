---
name: proxmox-ip-scan
description: >
  Discover free IPv4 addresses on a homelab LAN and carve them into the
  VIP / node-pool / MetalLB / DHCP ranges that `cluster-manifest-render`
  consumes. Uses `arp-scan --localnet` (needs root or cap_net_raw) and
  subtracts live hosts, DHCP leases, and Proxmox-reported VM IPs. Writes
  `clusters/<name>/values.env` only — never touches secrets or templates.
  Use when the user says "scan free IPs", "find free IPs", "carve IP
  ranges", "populate values.env", or "prep cluster IPs".
license: Apache-2.0
---

# proxmox-ip-scan

Discover the free-IP landscape on a `/24` homelab LAN and write a
`values.env` slice that satisfies the IP invariants `cluster-manifest-render`
enforces. The carved ranges use the same lowercase keys the renderer expects,
so the two skills chain directly:

```
proxmox-ip-scan  →  clusters/<name>/values.env  →  cluster-manifest-render
```

## When to run

- First provisioning of a new cluster (before `cluster-manifest-render`).
- Reclaiming IPs after a cluster is decommissioned (re-scan, new carve).

## Do NOT run

- On a production LAN without a change window — `arp-scan` is noisy and
  short-lived but still a scan.
- To populate secrets or provider tokens (this skill never writes secrets).

## Prerequisites

- `arp-scan` on `PATH` (`apt install arp-scan`). Needs root or `cap_net_raw`.
- Standard userland (`awk`, `sort`, `seq`); no `ipcalc`/`prips` required.
- Optional: `qm` (Proxmox VE CLI) reachable over SSH for guest-agent IP
  discovery.
- `cwd` should be the GitOps repo root (free IPs are written under
  `clusters/<cluster>/`).

## Flags

| Flag | Effect |
| --- | --- |
| `--cluster <name>` | (Required.) Target cluster directory under `clusters/`. |
| `--iface <iface>` | (Required.) LAN interface to scan (e.g. `vmbr0`). |
| `--cidr <cidr>` | (Required.) LAN subnet (e.g. `192.168.1.0/24`). |
| `--vip <ip>` | Pin the VIP. Otherwise picked as the first free IP ≥ `--vip-floor`. |
| `--vip-floor <ip>` | Lower bound for VIP selection. |
| `--worker-count <N>` | Default `8`. Consecutive IPs reserved for the node pool. |
| `--metallb-count <N>` | Default `40`. Minimum 32 enforced. |
| `--dhcp-start <ip>` | Router's DHCP range start (recommended). |
| `--dhcp-end <ip>` | Router's DHCP range end. |
| `--dhcp-leases <path>` | Default `/var/lib/dhcp/dhcpd.leases`. |
| `--proxmox-host <host>` | SSH target running `qm` for VM IP discovery. |
| `--force` | Overwrite an existing `values.env` instead of merging. |
| `--dry-run` | Print what would be written, write nothing. |
| `--fixture <dir>` | (Testing.) Use stubbed arp-scan + DHCP lease files. |

## Method

1. Enumerate all host IPs in `--cidr` (network + broadcast stripped).
2. Observed set = union of:
   - `arp-scan --interface=<iface> --localnet --plain` (parsed IP column)
   - DHCP leases (`lease <ip>` lines in `dhcpd.leases`; `dnsmasq.leases`)
   - Proxmox VM IPs (optional; `qm agent <vmid> network-get-interfaces` over SSH)
3. Free set = all hosts − observed − gateway (`.1`) − any supplied DHCP range.
4. Sort the free set ascending.
5. Carve:
   - **VIP** = first free IP ≥ `--vip-floor` (or the pinned `--vip`).
   - **Node pool** = next `--worker-count` consecutive free IPs.
   - Skip ≥ 1 free IP as a gap.
   - **MetalLB pool** = next `--metallb-count` consecutive free IPs (≥ 32).
   - Skip ≥ 1 free IP as a gap.
   - **DHCP range** = use `--dhcp-start`/`--dhcp-end` if supplied; otherwise
     emit a placeholder envelope with a warning (operator must confirm the
     router reservation).
6. Re-validate the carved partition against the same invariants
   `cluster-manifest-render` checks (disjoint, gap, MetalLB ≥ 32).
7. Write the IP keys below into `clusters/<cluster>/values.env`. Other keys in
   an existing file are preserved (merge); `--force` overwrites the whole file.

## Output fragment

```
# Written by proxmox-ip-scan at <utc-timestamp>
vip=192.168.1.30
node_pool_start=192.168.1.31
node_pool_end=192.168.1.38
metallb_pool_start=192.168.1.40
metallb_pool_end=192.168.1.79
dhcp_reserve_start=192.168.1.100
dhcp_reserve_end=192.168.1.199
lan_iface=vmbr0
```

These are exactly the keys `cluster-manifest-render` reads — no renaming step
between the two skills.

## Invariants

- Writes **only** to `clusters/<cluster>/values.env`.
- Never writes into templates, provider pins, or a secrets store.
- Refuses to overwrite an existing `values.env` without `--force` (it merges
  the owned keys instead).
- MetalLB pool is guaranteed ≥ 32 addresses; if fewer are free, the skill
  fails rather than emit a small pool.

## Failure modes

| Exit | Meaning |
| --- | --- |
| 30 | Not root and `--fixture` not provided. |
| 31 | Fewer free IPs than `1 + worker-count + metallb-count + gaps`. |
| 32 | `--iface` not found on the host. |
| 33 | `--metallb-count < 32`, or the carved partition fails overlap / gap / pool-size. |
| 34 | `values.env` exists and `--force` not passed (reserved; default is merge). |

## Security notes

- Never reads or writes provider tokens or any secret. The script only needs
  network reachability + root for `arp-scan`.
- Stubbed fixtures under `tests/fixtures/` let CI run the carve logic without
  scanning a real LAN.

## Example invocations

Scan + carve for a fresh cluster:

```bash
sudo ./skills/proxmox-ip-scan/scripts/scan.sh \
  --cluster homelab-01 \
  --iface vmbr0 \
  --cidr 192.168.1.0/24 \
  --vip-floor 192.168.1.30 \
  --dhcp-start 192.168.1.100 --dhcp-end 192.168.1.199
```

Dry-run from fixtures (no root needed):

```bash
./skills/proxmox-ip-scan/scripts/scan.sh \
  --cluster homelab-fixture \
  --iface vmbr0 \
  --cidr 192.168.1.0/24 \
  --vip-floor 192.168.1.30 \
  --dhcp-start 192.168.1.100 --dhcp-end 192.168.1.199 \
  --fixture ./skills/proxmox-ip-scan/tests/fixtures \
  --dry-run
```

## Assets in this skill directory

- `scripts/scan.sh` — the scan + carve + write entry point.
- `tests/run-tests.sh` + `tests/fixtures/` — fixture-based tests (no LAN/root).
- `README.md` — the discovery method, carve rationale, and troubleshooting.
