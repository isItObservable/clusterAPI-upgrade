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

## Importing into Claude

These skills follow the Anthropic [Agent Skills](https://docs.claude.com/en/docs/build-with-claude/agent-skills) format — a directory with a `SKILL.md` file that Claude loads into context when the skill's description matches user intent.

### Claude Code (CLI)

Clone the repo and install one or more skills into your Claude Code config:

```bash
git clone https://github.com/<your-fork>/cluster-api-migration.git
cp -r cluster-api-migration/skills/proxmox-k8s-template ~/.claude/skills/
cp -r cluster-api-migration/skills/proxmox-harbor-cache ~/.claude/skills/
```

Claude Code auto-discovers `~/.claude/skills/*/SKILL.md` on next launch. Confirm with `/skills`.

### As part of a plugin

Wrap the skills into a plugin marketplace entry:

```
my-plugin/
├── plugin.json
└── skills/
    ├── proxmox-k8s-template/
    │   └── SKILL.md
    └── proxmox-harbor-cache/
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
