# proxmox-api

The no-SSH path to a Proxmox VE cluster. This skill wraps the Proxmox REST API
(`/api2/json`) behind a small CLI and a sourceable Bash helper, covering the
calls a Cluster API / CAPMOX operator actually makes day to day.

It is intentionally narrow. It is **not** a full Proxmox SDK — it wraps the
specific read and lifecycle calls this repo's workflow needs, and deliberately
leaves destructive disk operations to the manual `qm` runbook.

## Why an API skill (vs `qm` over SSH)

- **No SSH on the box.** Read-only visibility and routine lifecycle actions go
  through a scoped API token, so the operator never needs root SSH on a node.
- **Cluster-wide answers.** `GET /cluster/resources?type=vm` and per-node
  storage status let you answer "where is VM X" / "is this store healthy
  everywhere" in one call, which the `qm` CLI (node-local) can't.
- **Scriptable pre-flights.** The CP disk-move runbook gates on a shared NFS
  store reading `active=1` on *every* node before `qm move-disk` is safe.
  `storage-active` automates exactly that check.

## Files

```
proxmox-api/
├── SKILL.md                     # agent-facing: when to invoke, command table
├── README.md                    # this file
├── scripts/
│   ├── pvapi.sh                 # sourceable: auth + TLS + pv_get/pv_post/pv_data
│   └── proxmox-api.sh           # CLI dispatcher (one subcommand per call)
└── tests/
    ├── run-tests.sh             # fixture tests; no live node, no real creds
    └── fixtures/
        ├── fake-curl.sh         # stub curl that serves canned JSON
        ├── nodes.json
        ├── storage-status.json
        └── vms.json
```

## Configuration

All configuration is environment variables — nothing is hard-coded:

| Variable | Required | Purpose |
|---|---|---|
| `PROXMOX_URL` | yes | Base URL, e.g. `https://your-proxmox-host:8006`. |
| `PROXMOX_TOKEN_ID` | yes | `user@realm!tokenname` (e.g. `user@realm!tokenname`). |
| `PROXMOX_TOKEN_SECRET` | yes | The token's UUID secret. Pull from your secret store. |
| `PROXMOX_TLS_INSECURE` | no | `1` to add `curl -k` for a self-signed node cert. Default off. |
| `PVAPI_CURL` | no | Override the `curl` binary (the tests point this at a stub). |

> **Never commit the secret.** Export it from a secret manager / Paperclip
> `adapterConfig.secretEnv` at runtime. The scripts only interpolate it into the
> `Authorization` header — they never echo, log, or write it.

## Creating the token (Proxmox side)

```bash
# On a Proxmox node, as root (one-time):
pveum user token add user@realm tokenname --privsep 0
# → prints the token id (user@realm!tokenname) and the secret UUID once.
```

Grant the token only the privileges you need (e.g. `VM.Audit` + `Datastore.Audit`
for read-only; add `VM.PowerMgmt` / `VM.Clone` for lifecycle and clone). Scope it
to a path/pool rather than handing out `PVEAdmin`.

## Command reference

See the table in [`SKILL.md`](./SKILL.md#commands). Quick tour:

```bash
CLI=./skills/proxmox-api/scripts/proxmox-api.sh

$CLI nodes                                  # node      status
$CLI storage-status pve1 local-lvm          # raw .data JSON for one node+store
$CLI storage-active shared-nfs          # per-node active flag; exit 3 if any !=1
$CLI vms                                     # vmid name node status (cluster-wide)
$CLI vms pve1                                # vmid name status (single node)
$CLI vm-config pve1 120                      # raw config JSON
$CLI vm-status pve1 120                      # raw current-status JSON
$CLI vm-start pve1 120                        # → task UPID
$CLI vm-shutdown pve1 120                     # → task UPID (graceful)
$CLI vm-stop pve1 120                         # → task UPID (hard)
$CLI clone pve1 9000 121 new-worker           # clone template 9000 → 121
```

### Using the helper library directly

```bash
source ./skills/proxmox-api/scripts/pvapi.sh
pv_data /nodes | jq -r '.[].node'
pv_data /nodes/pve1/storage/local-lvm/status | jq '{avail, total}'
```

## How it maps to the disk-move runbook

The AGENTS.md runbook for moving a control-plane boot volume to `local-lvm`
includes this check:

> Re-check `/api2/json/nodes/<node>/storage/<store>/status` across **all** nodes;
> once `active=1` everywhere, retry the same `qm move-disk` command.

`storage-active <store>` is that step, scripted: it walks every node from
`GET /nodes`, reads each store status, prints a per-node table, and exits `3`
if any node is not `active=1` — so it slots straight into a pre-flight without a
human eyeballing each node.

## Testing

```bash
./skills/proxmox-api/tests/run-tests.sh
```

The tests set `PVAPI_CURL` to `tests/fixtures/fake-curl.sh`, which routes each
`/api2/json` path to a canned fixture. This exercises the dispatcher, the
`.data` unwrapping, the `storage-active` all-nodes loop (both the healthy exit-0
path and the exit-3 failure path), and the missing-env guard — all without a
live Proxmox node or real credentials, so it is CI-safe.

## Troubleshooting

| Symptom | Likely cause / fix |
|---|---|
| `PROXMOX_URL is not set` | Export the three `PROXMOX_*` vars before calling. |
| `curl: (60) SSL certificate problem` | Self-signed node cert — set `PROXMOX_TLS_INSECURE=1`, or add the CA to the trust store (preferred). |
| HTTP 401 | Token id/secret wrong, or token lacks the privilege for that path. |
| `storage-active` exits 3 | The NFS store is in one of its intermittent unreachable windows on a node — re-run until all nodes read `active=1` before proceeding with a move. |
| `jq: command not found` | Install `jq`; the dispatcher parses JSON with it. |

## Roadmap

- Task-status polling (`GET /nodes/<n>/tasks/<upid>/status`) so lifecycle/clone
  calls can block until the task finishes instead of just returning a UPID.
- Optional `move-disk` wrapper **read-only preview** (never the `--delete`
  form), gated behind an explicit confirmation flag, if the runbook ever wants
  it driven by API.
