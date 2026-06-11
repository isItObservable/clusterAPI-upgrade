# Skills

Reusable, self-contained operational skills for Proxmox-based Cluster API environments. Each skill directory ships two Markdown files plus any supporting scripts and assets — see [Conventions](#conventions) below.

## Index

| Skill | What it does |
|---|---|
| [`proxmox-k8s-template`](./proxmox-k8s-template/SKILL.md) | Build a Proxmox VM template (Ubuntu 24.04 + pinned Kubernetes) ready for CAPMOX to clone. Three build paths: bash-on-node, Ansible, API-only. Pragmatic replacement for `kubernetes-sigs/image-builder` when it won't cooperate. |
| [`proxmox-harbor-cache`](./proxmox-harbor-cache/SKILL.md) | Stand up Harbor as a standalone Proxmox VM (outside any Kubernetes cluster) — pull-through cache for `docker.io` + private registry. Decouples the registry from cluster lifecycles, so upgrades and migrations don't break workload image pulls. |
| [`proxmox-ip-scan`](./proxmox-ip-scan/SKILL.md) | Scan a homelab `/24` for free IPv4 addresses and carve them into the VIP / node-pool / MetalLB / DHCP ranges — writing the lowercase keys `cluster-manifest-render` consumes. Subtracts live hosts, DHCP leases, and Proxmox VM IPs. |
| [`cluster-manifest-render`](./cluster-manifest-render/SKILL.md) | Render a workload cluster's Cluster API + CAPMOX manifests (`cluster` / `control-plane` / `workers` / `metallb`) from a small `values.env`, with IP-pool invariants (disjoint, gap rule, MetalLB ≥ 32) enforced before anything is written. |
| [`cluster-manifest-commit`](./cluster-manifest-commit/SKILL.md) | Commit one cluster's rendered manifests onto a conventional `capi/<cluster>/<change>` branch and open a PR, with a scope guard (only that cluster's directory may be dirty) and an auto-merge policy that keeps control-plane changes under human review. |
| [`clusterctl-bootstrap`](./clusterctl-bootstrap/SKILL.md) | Bootstrap (or additively extend) a Cluster API management cluster from pinned provider versions, snapshotting the installed providers under `management-cluster/providers/`. Wraps `clusterctl init`'s idempotent, additive model. |
| [`proxmox-api`](./proxmox-api/SKILL.md) | Talk to Proxmox VE over its REST API with a `PVEAPIToken` (no SSH): list nodes, read storage status (the per-node `active` flag the disk-move runbook gates on), list/inspect VMs, start/stop/shutdown, and clone a template. Creds from env only; fixture-tested. |
| [`kubectl`](./kubectl/SKILL.md) | Scriptable `kubectl` wrapper for Cluster API / CAPMOX cluster state — node readiness, CAPI `Cluster`/`KubeadmControlPlane`/`MachineDeployment` health, a `wait-nodes` gate — plus guarded `cordon`/`drain`/`uncordon` for the disk-move runbook. Reads `KUBECONFIG` from env. |
| [`kustomize`](./kustomize/SKILL.md) | Render and apply Kubernetes overlays: `build` (kustomize, or `kubectl kustomize` fallback), offline `validate`, `diff` against the cluster, and a guarded `apply`. Ships a working base + dev/prod overlay example. |
| [`ansible`](./ansible/SKILL.md) | Idempotent host preparation for Kubernetes / CAPMOX nodes — swap off, kernel modules, sysctls, and an optional containerd pull-through registry mirror — as a real `k8s-host-prep` role with a `syntax`/`ping`/`check`/`apply` runner. Inventory and SSH keys come from env. |
| [`terraform`](./terraform/SKILL.md) | Provision **standalone** Proxmox VMs (bastion, Harbor cache, bootstrap host) by cloning a template with the Telmate/proxmox provider. Connection + secret from `TF_VAR_*` env (secret marked `sensitive`). Cluster *nodes* stay with Cluster API, not Terraform. |

## Prerequisites / tooling

These skills automate a Proxmox + Cluster API workflow; they don't replace the
underlying tools. Before any of them are useful, have the following installed
and configured:

| Tool | Needed by | Notes |
|---|---|---|
| `clusterctl` | `clusterctl-bootstrap` | Version should match the CAPI/CAPMOX pins in `management-cluster/providers/*.yaml`. |
| `kubectl` | `kubectl`, `kustomize`, `clusterctl-bootstrap`, applying rendered manifests | A reachable kube-context for the bootstrap/management cluster (Kind for the initial pivot, then the Proxmox-hosted mgmt cluster). The `kubectl` skill reads `KUBECONFIG` from env. |
| `kustomize` (or `kubectl kustomize`) | `kustomize`, applying rendered manifests | The `kustomize` skill falls back to `kubectl kustomize` when a standalone binary isn't present. |
| Proxmox API access | `proxmox-api`, `proxmox-k8s-template`, `proxmox-ip-scan`, `proxmox-harbor-cache` | An API token (`PROXMOX_URL` + token id/secret). `proxmox-api` is the shared REST layer; the API template build path also needs `qemu-guest-agent` on a source template. |
| SSH to the Proxmox node **or** an Ansible inventory | `proxmox-k8s-template` (bash / ansible paths) | Only required for those build paths; the API path needs neither. |
| `ansible-core` + inventory/SSH | `ansible`, `proxmox-k8s-template` (ansible path) | An inventory plus SSH access to the target hosts (both from env). Runs the `k8s-host-prep` role and the template's Ansible build path. |
| `terraform` (+ Telmate/proxmox provider) | `terraform` | Connection + secret supplied via `TF_VAR_*` env (the secret is marked `sensitive`). Provisions standalone VMs only — cluster nodes stay with Cluster API. |
| `arp-scan` | `proxmox-ip-scan` | Needs root or `cap_net_raw`. Plus standard userland (`awk`, `sort`, `seq`). |
| `git` + push-capable remote | `cluster-manifest-commit` | Branch protection / reviewers govern merges; the skill never pushes to the base branch. |
| `containerd` with `hosts.d` support on nodes | `proxmox-harbor-cache` | The golden template already ships this; Harbor emits the drop-in to point at. |

All skill scripts read environment variables with sensible defaults — no
hard-coded node names, paths, or credentials. Secrets are never written by any
skill.

## End-to-end workflow

How the eleven skills compose for a real CAPMOX **0.7 → 0.8** cluster-api
migration. The diagram below traces the **core provisioning loop**; the other
operational skills sit underneath it (see *Supporting skills* after the
diagram). Read left-to-right; each box's output feeds the next.

```
                         ┌─────────────────────────┐
                         │   proxmox-k8s-template   │  golden VM template
                         │  (Ubuntu 24.04 + kube)   │  → source_node / template_id / os_image
                         └────────────┬────────────┘
                                      │ (templateID for the renderer)
 ┌──────────────────────┐            │
 │  clusterctl-bootstrap │  init / additively upgrade the CAPI **management**
 │  clusterctl init …    │  cluster to the pinned CAPMOX 0.8 provider
 │  --infrastructure     │  (one-time per mgmt cluster; idempotent + additive)
 │     proxmox           │
 └──────────────────────┘
                                      │
        ┌─────────────────────┐       │
        │   proxmox-ip-scan   │  scan the /24, carve VIP / node-pool /
        │  arp-scan --localnet │  MetalLB / DHCP ranges
        └──────────┬──────────┘
                   │ writes clusters/<name>/values.env (IP keys)
                   ▼
        ┌─────────────────────────┐
        │  cluster-manifest-render │  values.env + *.tmpl.yaml →
        │  (fails closed on IP     │  cluster.yaml / control-plane.yaml /
        │   invariants)            │  workers.yaml / metallb.yaml
        └──────────┬──────────────┘
                   │ rendered manifests under clusters/<name>/
                   ▼
        ┌─────────────────────────┐
        │  cluster-manifest-commit │  branch capi/<cluster>/<change>, scope-guarded
        │  (PR + auto-merge policy)│  commit, open PR → applied to the mgmt cluster
        └─────────────────────────┘

  proxmox-harbor-cache  ──  standalone, set up once.  Lives on its own Proxmox
                            VM (outside any cluster) so it survives the migration;
                            every workload cluster's containerd mirrors point at it.
```

**Order, in prose:**

1. **`proxmox-k8s-template`** — bake the golden image for the target Kubernetes
   version. Its `source_node` / `template_id` / `os_image` become inputs to the
   renderer's `values.env`.
2. **`clusterctl-bootstrap`** — initialize (or additively upgrade) the CAPI
   management cluster to the pinned CAPMOX 0.8 provider set. `clusterctl init`
   is idempotent and additive, so the 0.7 → 0.8 bump is a re-init against the
   updated pins in `management-cluster/providers/`.
3. **`proxmox-ip-scan`** — discover free IPs on the LAN and carve them into the
   VIP / node-pool / MetalLB / DHCP keys of `clusters/<name>/values.env`.
4. **`cluster-manifest-render`** — render the workload cluster's manifest set
   from `values.env` + templates. It validates the IP partition first and
   fails closed rather than writing a partial set.
5. **`cluster-manifest-commit`** — put just that cluster's diff on a
   `capi/<cluster>/<change>` branch and open a PR (scope-guarded; control-plane
   changes require review).
6. **`proxmox-harbor-cache`** — independent of the per-cluster loop. Stand it up
   once on its own VM; point each cluster's containerd registry mirrors at it so
   image pulls don't depend on (or break with) any cluster's lifecycle.

Steps 3–5 repeat per workload cluster; steps 1, 2, and 6 are infrastructure you
set up once and reuse across the fleet.

**Supporting skills.** The core loop above leans on five operational skills that
don't get their own box but show up at every step:

- **`proxmox-api`** — the REST layer under the Proxmox-facing skills. Templating
  (`proxmox-k8s-template`), IP discovery (`proxmox-ip-scan`), and the Harbor VM
  (`proxmox-harbor-cache`) all read node/storage/VM state and drive clones
  through it with an API token instead of SSH.
- **`ansible`** — host preparation for Kubernetes / CAPMOX nodes (swap off,
  kernel modules, sysctls, optional containerd pull-through mirror) before they
  join a cluster; also backs the template's Ansible build path.
- **`kubectl`** and **`kustomize`** — drive cluster state once nodes are up:
  node/CAPI readiness gates plus guarded `cordon`/`drain`/`uncordon`
  (`kubectl`), and overlay `build`/`validate`/`diff`/`apply` (`kustomize`).
- **`terraform`** — provisions the **standalone** VMs that live outside any
  cluster (bastion, the Harbor cache, a bootstrap host). Cluster *nodes* stay
  with Cluster API; Terraform never touches them.

## Importing into Claude

These skills follow the Anthropic [Agent Skills](https://docs.claude.com/en/docs/build-with-claude/agent-skills) format — a directory with a `SKILL.md` file that Claude loads into context when the skill's description matches user intent.

### Claude Code (CLI)

Clone the repo and install the skills into your Claude Code config:

```bash
git clone https://github.com/isItObservable/clusterAPI-upgrade.git
# Install all eleven skills at once:
cp -r clusterAPI-upgrade/skills/* ~/.claude/skills/
```

Or copy just the ones you need:

```bash
cp -r clusterAPI-upgrade/skills/proxmox-k8s-template   ~/.claude/skills/
cp -r clusterAPI-upgrade/skills/proxmox-harbor-cache   ~/.claude/skills/
cp -r clusterAPI-upgrade/skills/proxmox-ip-scan        ~/.claude/skills/
cp -r clusterAPI-upgrade/skills/cluster-manifest-render ~/.claude/skills/
cp -r clusterAPI-upgrade/skills/cluster-manifest-commit ~/.claude/skills/
cp -r clusterAPI-upgrade/skills/clusterctl-bootstrap   ~/.claude/skills/
cp -r clusterAPI-upgrade/skills/proxmox-api            ~/.claude/skills/
cp -r clusterAPI-upgrade/skills/kubectl                ~/.claude/skills/
cp -r clusterAPI-upgrade/skills/kustomize              ~/.claude/skills/
cp -r clusterAPI-upgrade/skills/ansible               ~/.claude/skills/
cp -r clusterAPI-upgrade/skills/terraform             ~/.claude/skills/
```

Claude Code auto-discovers `~/.claude/skills/*/SKILL.md` on next launch. Confirm with `/skills`.

### As part of a plugin

Wrap the skills into a plugin marketplace entry — include every skill you want to ship:

```
my-plugin/
├── plugin.json
└── skills/
    ├── proxmox-k8s-template/
    │   └── SKILL.md
    ├── proxmox-harbor-cache/
    │   └── SKILL.md
    ├── proxmox-ip-scan/
    │   └── SKILL.md
    ├── cluster-manifest-render/
    │   └── SKILL.md
    ├── cluster-manifest-commit/
    │   └── SKILL.md
    ├── clusterctl-bootstrap/
    │   └── SKILL.md
    ├── proxmox-api/
    │   └── SKILL.md
    ├── kubectl/
    │   └── SKILL.md
    ├── kustomize/
    │   └── SKILL.md
    ├── ansible/
    │   └── SKILL.md
    └── terraform/
        └── SKILL.md
```

Then install the plugin with `/plugin install` from its marketplace URL.

### Claude Agent SDK

Point `skillsPath` at the `skills/` directory when creating the agent — the SDK will load every SKILL.md underneath.

## Conventions

Every skill under this directory follows the same shape:

- **`SKILL.md`** — agent-oriented. YAML frontmatter with `name` + `description` (the description is what triggers the skill on user intent). Body is operational: what Claude should do when invoked, inputs to gather, commands to run, snippets to emit, how to validate. Keep it tight — long reference material belongs in the README.
- **`README.md`** — human-oriented. Full walkthrough, prerequisites, prose explanations, troubleshooting catalogue, and an improvement roadmap. This is what someone browsing the repo on GitHub reads.
- **Scripts and assets** (`*.sh`, `ansible/`, `api/`, `hosts.d/`, etc.) live alongside the two Markdown files. SKILL.md references them by relative path.
- All scripts use environment variables with sensible defaults — no hard-coded node names, paths, or credentials.
- No references to private infrastructure, ticket trackers, or internal frameworks — skills should be usable by anyone running Proxmox.
- Destructive operations require explicit confirmation or an opt-in `--force` flag.

## Contributing

New skills are welcome. Suggested candidates:

- `capmox-pivot` — automates the Kind-bootstrap → Proxmox-mgmt pivot from Phase 3/4 of the migration.
- `proxmox-vm-backup-policy` — wires Proxmox `vzdump` jobs to a NAS target for the Harbor VM and any other pets you keep.
