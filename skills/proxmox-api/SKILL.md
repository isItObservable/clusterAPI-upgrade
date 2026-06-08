---
name: proxmox-api
description: >
  Talk to a Proxmox VE cluster over its REST API (`/api2/json`) using a
  PVEAPIToken — no SSH, no interactive `qm`. Wraps auth + the calls a
  CAPI/CAPMOX operator actually makes: list nodes, read storage status
  (the per-node `active` flag the disk-move runbook gates on), list VMs
  cluster-wide, read VM config/status, start/stop/shutdown a VM, and clone
  a template. Reads PROXMOX_URL / PROXMOX_TOKEN_ID / PROXMOX_TOKEN_SECRET
  from the environment and never prints or commits the secret. Use when the
  user says "check Proxmox storage status", "is the NFS store active on all
  nodes", "list VMs via the API", "start/stop a VM through the API", or
  "clone the template over the API".
license: Apache-2.0
---

# proxmox-api

A thin, scriptable wrapper over the Proxmox VE REST API for the handful of
calls this repo's Cluster API / CAPMOX workflow depends on. It is the
no-SSH path: everything goes through an API token against `/api2/json`.

Two files do the work:

- `scripts/pvapi.sh` — sourceable auth/TLS helper (`pv_get`, `pv_post`, `pv_data`).
- `scripts/proxmox-api.sh` — a CLI dispatcher with one subcommand per call.

## When to use

- Read-only cluster visibility: which nodes exist, what state a storage pool
  is in, what VMs are running where.
- The `storage-active` pre-flight in the CP disk-move runbook — a shared NFS
  store must report `active=1` on **every** node before `qm move-disk` is safe.
- VM lifecycle (start / shutdown / stop) and template clone when you want it
  driven by the API rather than `qm` over SSH.

## Do NOT use

- For destructive disk operations (`move-disk --delete`, `delsnapshot`).
  Those stay manual/`qm` per the runbook — this skill deliberately does not
  wrap them.
- To store credentials. The skill reads them from env at call time and never
  writes them anywhere.

## Prerequisites

- `curl` and `jq` on `PATH`.
- A Proxmox API token with the privileges for the calls you make. Export:
  - `PROXMOX_URL` — e.g. `https://your-proxmox-host:8006`
  - `PROXMOX_TOKEN_ID` — e.g. `user@realm!tokenname`
  - `PROXMOX_TOKEN_SECRET` — the token's UUID secret
- Optional: `PROXMOX_TLS_INSECURE=1` if the node uses a self-signed cert
  (adds `curl -k`). Default is off — prefer a trusted CA.

## Commands

| Command | API call | Output |
| --- | --- | --- |
| `nodes` | `GET /nodes` | `<node>\t<status>` per line |
| `storage-status <node> <store>` | `GET /nodes/<node>/storage/<store>/status` | raw `.data` JSON |
| `storage-active <store>` | the above across **all** nodes | `<node>\tactive=<0\|1>`; exit 3 if any node ≠ 1 |
| `vms [node]` | `GET /cluster/resources?type=vm` (or `/nodes/<node>/qemu`) | vmid / name / node / status |
| `vm-config <node> <vmid>` | `GET .../qemu/<vmid>/config` | raw `.data` JSON |
| `vm-status <node> <vmid>` | `GET .../qemu/<vmid>/status/current` | raw `.data` JSON |
| `vm-start \| vm-shutdown \| vm-stop <node> <vmid>` | `POST .../status/<verb>` | task UPID |
| `clone <node> <template-vmid> <newid> [name]` | `POST .../qemu/<tmpl>/clone` | task UPID |

## Auth model

Proxmox API tokens authenticate with a single header — no ticket/CSRF dance:

```
Authorization: PVEAPIToken=USER@REALM!TOKENID=SECRET
```

`pvapi.sh` builds this from the three env vars. The secret is only ever
interpolated into the curl header; it is never echoed, logged, or written.

## Exit codes

| Exit | Meaning |
| --- | --- |
| 0 | Success. |
| 1 | Missing required env, bad usage, or unknown command. |
| 3 | `storage-active`: the store is not `active=1` on at least one node. |
| (curl) | Network/HTTP failures surface curl's own non-zero exit (`-fsS`). |

## Examples

```bash
export PROXMOX_URL=https://your-proxmox-host:8006
export PROXMOX_TOKEN_ID='user@realm!tokenname'
export PROXMOX_TOKEN_SECRET=********           # from your secret store, not here

# Which nodes are up?
./skills/proxmox-api/scripts/proxmox-api.sh nodes

# Disk-move pre-flight: is the shared NFS pool healthy everywhere?
./skills/proxmox-api/scripts/proxmox-api.sh storage-active shared-nfs

# Everything CAPMOX provisioned, cluster-wide:
./skills/proxmox-api/scripts/proxmox-api.sh vms
```

Using the library directly:

```bash
source ./skills/proxmox-api/scripts/pvapi.sh
pv_data /nodes/pve1/storage/local-lvm/status | jq '.avail'
```

## Testing

`tests/run-tests.sh` points `PVAPI_CURL` at `tests/fixtures/fake-curl.sh`, a
stub that serves canned JSON, so the dispatcher logic (including the
`storage-active` all-nodes gate and its exit-3 failure path) is exercised with
no live Proxmox node and no real credentials.

```bash
./skills/proxmox-api/tests/run-tests.sh
```

## Security notes

- Credentials are read from the environment at call time and never persisted.
- Keep `PROXMOX_TLS_INSECURE` off unless you knowingly run with a self-signed
  cert; prefer adding the node's CA to the trust store.
- The wrapper intentionally omits destructive disk operations — those remain
  deliberate, manual `qm` steps in the runbook.

## Assets in this skill directory

- `scripts/pvapi.sh` — sourceable auth/TLS helper.
- `scripts/proxmox-api.sh` — the CLI dispatcher.
- `tests/run-tests.sh` + `tests/fixtures/` — fixture-based tests (no node, no creds).
- `README.md` — call catalogue, auth detail, and troubleshooting.
