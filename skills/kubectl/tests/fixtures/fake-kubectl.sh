#!/usr/bin/env bash
# fake-kubectl.sh — stand-in for `kubectl` used by the kubectl skill tests.
# Inspects the argument list and emits canned output instead of talking to a
# real cluster. Honours two env toggles to drive failure paths:
#   FAKE_NODE_NOTREADY=1   -> one node reports Ready=False
#   FAKE_CAPI_BAD=1        -> the Cluster object reports Ready=False
set -euo pipefail

# Drop leading global flags we don't care about (e.g. --context X).
args=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --context) shift 2 ;;
        *) args+=("$1"); shift ;;
    esac
done
set -- "${args[@]}"

verb="${1:-}"; sub="${2:-}"

if [[ "$verb" == "config" && "$sub" == "get-contexts" ]]; then
    printf 'mgmt-admin@mgmt\nworkload-admin@workload\n'
    exit 0
fi

if [[ "$verb" == "get" ]]; then
    case "$sub" in
        nodes)
            if [[ "${FAKE_NODE_NOTREADY:-0}" == "1" ]]; then
                printf 'cp-0\tTrue\tv1.30.2\n'
                printf 'worker-0\tFalse\tv1.30.2\n'
            else
                printf 'cp-0\tTrue\tv1.30.2\n'
                printf 'worker-0\tTrue\tv1.30.2\n'
            fi
            exit 0 ;;
        clusters.cluster.x-k8s.io)
            if [[ "$*" == *"-o json"* ]]; then
                local_ready="True"; [[ "${FAKE_CAPI_BAD:-0}" == "1" ]] && local_ready="False"
                printf '{"items":[{"kind":"Cluster","metadata":{"name":"demo"},"status":{"conditions":[{"type":"Ready","status":"%s","reason":"-"}]}}]}' "$local_ready"
            else
                printf 'default\tdemo\tProvisioned\n'
            fi
            exit 0 ;;
        kubeadmcontrolplanes.controlplane.cluster.x-k8s.io)
            printf '{"items":[{"kind":"KubeadmControlPlane","metadata":{"name":"demo-cp"},"status":{"conditions":[{"type":"Ready","status":"True","reason":"-"}]}}]}'
            exit 0 ;;
        machinedeployments.cluster.x-k8s.io)
            printf '{"items":[{"kind":"MachineDeployment","metadata":{"name":"demo-md"},"status":{"conditions":[{"type":"Ready","status":"True","reason":"-"}]}}]}'
            exit 0 ;;
        machines.cluster.x-k8s.io)
            printf 'default\tdemo-cp-abc\tRunning\tcp-0\n'
            printf 'default\tdemo-md-xyz\tRunning\tworker-0\n'
            exit 0 ;;
    esac
fi

case "$verb" in
    cordon)   printf 'node/%s cordoned\n' "$sub"; exit 0 ;;
    uncordon) printf 'node/%s uncordoned\n' "$sub"; exit 0 ;;
    drain)    printf 'node/%s drained\n' "$sub"; exit 0 ;;
esac

echo "fake-kubectl: no fixture for: $*" >&2
exit 64
