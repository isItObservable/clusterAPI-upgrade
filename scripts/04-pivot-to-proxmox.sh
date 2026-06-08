#!/usr/bin/env bash
# =============================================================================
# 04-pivot-to-proxmox.sh — Phase 4 of the CAPMOX migration.
#
# Pivot: 'clusterctl move' from the Kind bootstrap cluster to the new
# Proxmox-hosted management cluster. After this, the new cluster manages
# itself (self-hosted). Then delete Kind — its job is done.
#
# Prerequisites:
#   - scripts/03-provision-new-mgmt.sh completed
#   - ~/.kube/capmox-mgmt-prod.kubeconfig exists and reaches the new mgmt
#   - CAPI + CAPMOX providers installed on the new mgmt
#   - proxmox-credentials Secret applied on the new mgmt
# =============================================================================
set -euo pipefail

KIND_CONTEXT="kind-capmox-mgmt-v08"
MGMT_CLUSTER_NAME="capmox-mgmt-prod"
MGMT_KUBECONFIG="${HOME}/.kube/${MGMT_CLUSTER_NAME}.kubeconfig"

echo "============================================="
echo "  Phase 4 — Pivot: Kind -> ${MGMT_CLUSTER_NAME}"
echo "============================================="

# ---- 1/4  Verify both sides are reachable --------------------------------
echo ""
echo "[1/4] Verifying contexts..."
kubectl --context "${KIND_CONTEXT}" cluster-info > /dev/null 2>&1 || {
  echo "ERROR: Kind context ${KIND_CONTEXT} not reachable."
  exit 1
}
kubectl --kubeconfig "${MGMT_KUBECONFIG}" cluster-info > /dev/null 2>&1 || {
  echo "ERROR: New mgmt cluster not reachable via ${MGMT_KUBECONFIG}."
  exit 1
}

echo "       Checking destination providers..."
kubectl --kubeconfig "${MGMT_KUBECONFIG}" get deployment capmox-controller-manager \
  -n capmox-system -o jsonpath='{.status.readyReplicas}' | grep -q '^[1-9]' || {
  echo "ERROR: CAPMOX controller not ready on ${MGMT_CLUSTER_NAME}."
  echo "       Did scripts/03-provision-new-mgmt.sh complete successfully?"
  exit 1
}

kubectl --kubeconfig "${MGMT_KUBECONFIG}" get secret proxmox-credentials \
  -n default > /dev/null 2>&1 || {
  echo "ERROR: proxmox-credentials Secret missing on ${MGMT_CLUSTER_NAME}."
  echo "       Apply manifests/01-proxmox-credentials.yaml on the new mgmt first."
  exit 1
}

# ---- 2/4  Run clusterctl move (Kind -> Proxmox mgmt) ---------------------
echo ""
echo "[2/4] Running clusterctl move: ${KIND_CONTEXT} -> ${MGMT_CLUSTER_NAME}..."
echo ""
echo "       This transfers the Cluster object that represents the new mgmt"
echo "       itself — after this, the new mgmt cluster manages its own"
echo "       lifecycle. Existing Proxmox VMs are NOT touched."
echo ""
read -p "  Press Enter to proceed (Ctrl+C to abort)..."

clusterctl move \
  --kubeconfig-context "${KIND_CONTEXT}" \
  --to-kubeconfig "${MGMT_KUBECONFIG}"

# ---- 3/4  Verify self-hosting -------------------------------------------
echo ""
echo "[3/4] Verifying ${MGMT_CLUSTER_NAME} now owns its own Cluster object..."
kubectl --kubeconfig "${MGMT_KUBECONFIG}" get clusters -A
kubectl --kubeconfig "${MGMT_KUBECONFIG}" get machines -A

echo ""
echo "Verifying Kind has no remaining Cluster objects..."
REMAINING=$(kubectl --context "${KIND_CONTEXT}" get clusters -A --no-headers 2>/dev/null | wc -l | tr -d ' ')
if [ "${REMAINING}" != "0" ]; then
  echo "ERROR: Kind still has ${REMAINING} Cluster object(s)."
  echo "       Not deleting Kind. Investigate:"
  echo "         kubectl --context ${KIND_CONTEXT} get clusters -A"
  exit 1
fi
echo "       Kind is empty."

# ---- 4/4  Tear down Kind -------------------------------------------------
echo ""
echo "[4/4] Tearing down Kind bootstrap cluster..."
read -p "  Confirm Kind deletion. Press Enter (Ctrl+C to keep Kind)..."
kind delete cluster --name capmox-mgmt-v08

echo ""
echo "============================================="
echo "  Pivot complete."
echo "  The management plane now lives on Proxmox,"
echo "  and it is managing itself."
echo "============================================="
echo ""
echo "NEXT — Phase 5 is manual by design. For each old v0.7 workload cluster:"
echo ""
echo "  1. Back up app workloads inside the cluster (Velero / PVC snapshots)."
echo "  2. Copy manifests/02-workload-cluster.yaml per cluster; adjust name,"
echo "     spec.controlPlaneEndpoint.host (unique VIP), InClusterIPPool,"
echo "     sourceNode, templateID."
echo "  3. Apply on the NEW mgmt:"
echo "       kubectl --kubeconfig ~/.kube/${MGMT_CLUSTER_NAME:-capmox-mgmt-prod}.kubeconfig \\"
echo "         apply -f manifests/02-workload-<name>.yaml"
echo "  4. Wait for Available=true, restore apps, cut traffic over."
echo "  5. UNPAUSE the old cluster on the old mgmt, then delete:"
echo "       kubectl --context <OLD_CTX> patch cluster <name> -n <ns> \\"
echo "         --type merge -p '{\"spec\":{\"paused\": false}}'"
echo "       kubectl --context <OLD_CTX> delete cluster <name> -n <ns>"
echo ""
echo "Why no script: clusterctl v1.12 refuses a v1beta1 source mgmt, and"
echo "CAPI maintainers state clusterctl move is not a migration tool."
echo "See MIGRATION-RUNBOOK.md \"Phase 6 — Migrate old workload clusters\"."
