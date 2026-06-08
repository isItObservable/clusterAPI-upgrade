#!/usr/bin/env bash
# =============================================================================
# 01-backup-existing.sh — Backup all CAPI & CAPMOX objects from the OLD
#                          management cluster before migration.
# =============================================================================
# Run this BEFORE doing anything else. It creates a timestamped backup
# directory with every CAPI-related resource exported as YAML.
#
# Prerequisites:
#   - kubectl configured to talk to the OLD management cluster
#   - clusterctl installed
# =============================================================================
set -euo pipefail

BACKUP_DIR="./capi-backup-$(date +%Y%m%d-%H%M%S)"
mkdir -p "${BACKUP_DIR}"

echo "============================================="
echo "  CAPI Migration — Step 1: Backup"
echo "  Target directory: ${BACKUP_DIR}"
echo "============================================="

# ---- 1. List all workload clusters ------------------------------------------
echo ""
echo "[1/5] Discovering workload clusters..."
CLUSTERS=$(kubectl get clusters -A -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}{"\n"}{end}')
echo "Found clusters:"
echo "${CLUSTERS}"
echo "${CLUSTERS}" > "${BACKUP_DIR}/cluster-list.txt"

# ---- 2. Pause all workload clusters ----------------------------------------
echo ""
echo "[2/5] Pausing all workload clusters..."
for CLUSTER in ${CLUSTERS}; do
  NS=$(echo "${CLUSTER}" | cut -d'/' -f1)
  NAME=$(echo "${CLUSTER}" | cut -d'/' -f2)
  echo "  Pausing ${NS}/${NAME}..."
  kubectl patch cluster "${NAME}" -n "${NS}" \
    --type merge \
    -p '{"spec":{"paused": true}}'
done
echo "All clusters paused."

# ---- 3. Export all CAPI resources -------------------------------------------
echo ""
echo "[3/5] Exporting CAPI resources..."

CAPI_RESOURCES=(
  "clusters.cluster.x-k8s.io"
  "machinedeployments.cluster.x-k8s.io"
  "machinesets.cluster.x-k8s.io"
  "machines.cluster.x-k8s.io"
  "kubeadmcontrolplanes.controlplane.cluster.x-k8s.io"
  "kubeadmconfigtemplates.bootstrap.cluster.x-k8s.io"
  "kubeadmconfigs.bootstrap.cluster.x-k8s.io"
)

for RESOURCE in "${CAPI_RESOURCES[@]}"; do
  FILENAME=$(echo "${RESOURCE}" | cut -d'.' -f1)
  echo "  Exporting ${RESOURCE}..."
  kubectl get "${RESOURCE}" -A -o yaml > "${BACKUP_DIR}/${FILENAME}.yaml" 2>/dev/null || true
done

# ---- 4. Export all CAPMOX (infrastructure) resources ------------------------
echo ""
echo "[4/5] Exporting CAPMOX infrastructure resources..."

CAPMOX_RESOURCES=(
  "proxmoxclusters.infrastructure.cluster.x-k8s.io"
  "proxmoxmachinetemplates.infrastructure.cluster.x-k8s.io"
  "proxmoxmachines.infrastructure.cluster.x-k8s.io"
)

for RESOURCE in "${CAPMOX_RESOURCES[@]}"; do
  FILENAME=$(echo "${RESOURCE}" | cut -d'.' -f1)
  echo "  Exporting ${RESOURCE}..."
  kubectl get "${RESOURCE}" -A -o yaml > "${BACKUP_DIR}/${FILENAME}.yaml" 2>/dev/null || true
done

# ---- 5. Export IPAM resources -----------------------------------------------
echo ""
echo "[5/5] Exporting IPAM and Secret resources..."
kubectl get inclusterippools -A -o yaml > "${BACKUP_DIR}/inclusterippools.yaml" 2>/dev/null || true
kubectl get secrets -A -l platform.ionos.com/secret-type=proxmox-credentials \
  -o yaml > "${BACKUP_DIR}/proxmox-secrets.yaml" 2>/dev/null || true

# ---- 6. clusterctl move --to-directory (full portable backup) ---------------
echo ""
echo "[BONUS] Creating portable clusterctl backup..."
clusterctl move --to-directory "${BACKUP_DIR}/clusterctl-backup" || {
  echo "  WARNING: clusterctl move --to-directory failed."
  echo "  This is expected if running an older clusterctl. The YAML exports above are sufficient."
}

echo ""
echo "============================================="
echo "  Backup complete: ${BACKUP_DIR}"
echo "============================================="
echo ""
echo "Contents:"
ls -la "${BACKUP_DIR}/"
echo ""
echo "NEXT STEP: Run 02-setup-new-mgmt.sh to bootstrap"
echo "           the new management cluster."
