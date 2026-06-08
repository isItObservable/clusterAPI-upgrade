#!/usr/bin/env bash
# kctl.sh — scriptable kubectl wrapper for Cluster API / CAPMOX cluster state.
#
# Reads kubeconfig + context from the environment; never embeds an endpoint or
# token. See ../SKILL.md and ../README.md for the command catalogue.
#
# Env (read at call time):
#   KUBECONFIG    path to kubeconfig (standard kubectl behaviour)
#   KCONTEXT      optional context name -> adds --context
#   KNS           optional default namespace for namespaced calls
#   KUBECTL_BIN   kubectl binary override (tests stub this); default "kubectl"

set -euo pipefail

die() { printf '[kubectl] FATAL: %s\n' "$*" >&2; exit 1; }

KBIN="${KUBECTL_BIN:-kubectl}"

# Build the common flag set once. KUBECONFIG is honoured by kubectl natively;
# we only add --context when KCONTEXT is set.
_k() {
    local -a flags=()
    [[ -n "${KCONTEXT:-}" ]] && flags+=(--context "$KCONTEXT")
    "$KBIN" "${flags[@]}" "$@"
}

usage() {
    sed -n '2,12p' "$0" >&2
    cat >&2 <<'EOF'

Usage: kctl.sh <command> [args]
  contexts                 list kubeconfig contexts
  nodes                    node Ready/version table
  wait-nodes [timeout]     block until all nodes Ready (default 300s; exit 3 on timeout)
  capi-clusters            CAPI Cluster objects (all namespaces)
  machines [cluster]       CAPI Machine objects, optionally filtered by cluster
  capi-health              Ready condition of Cluster/KCP/MachineDeployment (exit 3 if any not Ready)
  cordon <node>            mark node unschedulable
  drain <node> --yes       evict workloads (requires --yes)
  uncordon <node>          mark node schedulable
EOF
    exit 1
}

cmd_contexts() { _k config get-contexts -o name; }

# node Ready table: <name>\t<Ready>\t<kubeletVersion>
cmd_nodes() {
    _k get nodes \
      -o 'custom-columns=NAME:.metadata.name,READY:.status.conditions[?(@.type=="Ready")].status,VERSION:.status.nodeInfo.kubeletVersion' \
      --no-headers
}

cmd_wait_nodes() {
    local timeout="${1:-300}" waited=0 interval=10
    while :; do
        # A node is ready when its Ready condition == True.
        local out total ready
        out="$(cmd_nodes)" || die "kubectl get nodes failed"
        total="$(printf '%s\n' "$out" | grep -c . || true)"
        ready="$(printf '%s\n' "$out" | awk '$2=="True"' | grep -c . || true)"
        printf '[kubectl] %s/%s nodes Ready (%ss elapsed)\n' "$ready" "$total" "$waited" >&2
        if [[ "$total" -gt 0 && "$ready" -eq "$total" ]]; then
            printf 'all %s nodes Ready\n' "$total"; return 0
        fi
        [[ "$waited" -ge "$timeout" ]] && { printf 'timeout: %s/%s Ready after %ss\n' "$ready" "$total" "$timeout" >&2; return 3; }
        sleep "$interval"; waited=$((waited+interval))
    done
}

cmd_capi_clusters() {
    _k get clusters.cluster.x-k8s.io -A \
      -o 'custom-columns=NS:.metadata.namespace,NAME:.metadata.name,PHASE:.status.phase' \
      --no-headers
}

cmd_machines() {
    local cluster="${1:-}" sel=()
    [[ -n "$cluster" ]] && sel=(-l "cluster.x-k8s.io/cluster-name=$cluster")
    _k get machines.cluster.x-k8s.io -A "${sel[@]}" \
      -o 'custom-columns=NS:.metadata.namespace,NAME:.metadata.name,PHASE:.status.phase,NODE:.status.nodeRef.name' \
      --no-headers
}

# Print Ready condition for each Cluster/KCP/MachineDeployment; exit 3 if any
# is not Ready. Uses jq when available for robust condition extraction.
cmd_capi_health() {
    command -v jq >/dev/null 2>&1 || die "capi-health needs jq on PATH"
    local kinds="clusters.cluster.x-k8s.io kubeadmcontrolplanes.controlplane.cluster.x-k8s.io machinedeployments.cluster.x-k8s.io"
    local bad=0 k json
    for k in $kinds; do
        json="$(_k get "$k" -A -o json 2>/dev/null || echo '{"items":[]}')"
        while IFS=$'\t' read -r kind name ready reason; do
            [[ -z "$kind" ]] && continue
            printf '%s/%s\t%s\t%s\n' "$kind" "$name" "$ready" "$reason"
            [[ "$ready" != "True" ]] && bad=1
        done < <(printf '%s' "$json" | jq -r '
            .items[] |
            [ (.kind),
              (.metadata.name),
              ((.status.conditions // [])[] | select(.type=="Ready") | .status) // "Unknown",
              ((.status.conditions // [])[] | select(.type=="Ready") | .reason) // "-"
            ] | @tsv')
    done
    [[ "$bad" -eq 0 ]] || return 3
}

cmd_cordon()   { [[ -n "${1:-}" ]] || usage; _k cordon "$1"; }
cmd_uncordon() { [[ -n "${1:-}" ]] || usage; _k uncordon "$1"; }
cmd_drain() {
    local node="${1:-}"; [[ -n "$node" ]] || usage
    shift || true
    if [[ "${1:-}" != "--yes" ]]; then
        printf '[kubectl] refusing to drain %s without --yes (this evicts workloads)\n' "$node" >&2
        return 1
    fi
    _k drain "$node" --ignore-daemonsets --delete-emptydir-data --timeout=300s
}

main() {
    local cmd="${1:-}"; shift || true
    case "$cmd" in
        contexts)      cmd_contexts ;;
        nodes)         cmd_nodes ;;
        wait-nodes)    cmd_wait_nodes "$@" ;;
        capi-clusters) cmd_capi_clusters ;;
        machines)      cmd_machines "$@" ;;
        capi-health)   cmd_capi_health ;;
        cordon)        cmd_cordon "$@" ;;
        drain)         cmd_drain "$@" ;;
        uncordon)      cmd_uncordon "$@" ;;
        ""|-h|--help)  usage ;;
        *)             printf '[kubectl] unknown command: %s\n' "$cmd" >&2; usage ;;
    esac
}

main "$@"
