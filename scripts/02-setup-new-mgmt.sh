#!/usr/bin/env bash
# =============================================================================
# 02-setup-new-mgmt.sh — Bootstrap a NEW management cluster with
#                         CAPI v1.12 + CAPMOX v0.8
# =============================================================================
# This script:
#   1. Creates a local Kind cluster as the new management cluster
#   2. Installs CAPI v1.12 + CAPMOX v0.8 + in-cluster IPAM
#   3. Verifies all controllers are running
#
# Prerequisites:
#   - kind, kubectl, clusterctl (v1.12+) installed
#   - ~/.cluster-api/clusterctl.yaml configured (see clusterctl.yaml in this repo)
#   - Docker running
#
# NOTE: If you already have a dedicated management cluster (not Kind),
#       skip the Kind creation and run clusterctl init directly.
# =============================================================================
set -euo pipefail

MGMT_CLUSTER_NAME="capmox-mgmt-v08"

# NOTE: Kind is a BOOTSTRAP — it only exists long enough to provision the
# future Proxmox-hosted management cluster and pivot. We do NOT pin the
# Kind node image to the workload target (1.35.3); Kind's own release
# cadence lags mainline Kubernetes and 'kindest/node:v1.35.3' may not be
# published yet on Docker Hub. Kind's default node image is fine for
# hosting CAPI controllers.

echo "============================================="
echo "  CAPI Migration — Step 2: Kind bootstrap cluster"
echo "============================================="

# ---- 1. Create Kind bootstrap cluster --------------------------------------
echo ""
echo "[1/4] Creating Kind bootstrap cluster: ${MGMT_CLUSTER_NAME}..."
echo "       (Kind is temporary — it will be deleted after the pivot in Phase 4.)"

cat <<EOF | kind create cluster --name "${MGMT_CLUSTER_NAME}" --config=-
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
nodes:
  - role: control-plane
EOF

kubectl cluster-info --context "kind-${MGMT_CLUSTER_NAME}"
echo "Kind cluster created."

# ---- 2. Install CAPI + CAPMOX providers ------------------------------------
echo ""
echo "[2/4] Installing Cluster API providers..."
echo "  - Core:           cluster-api (v1.12.x)"
echo "  - Bootstrap:      kubeadm"
echo "  - Control Plane:  kubeadm"
echo "  - Infrastructure: proxmox (CAPMOX v0.8.x)"
echo "  - IPAM:           in-cluster"
echo "  - Feature gate:   EXP_CLUSTER_RESOURCE_SET=true (enables CRS)"
echo ""

# ClusterResourceSet is an experimental CAPI feature that auto-applies a
# ConfigMap or Secret into a workload cluster as soon as its
# ControlPlaneInitialized condition flips True. We use it to install Cilium
# without having to helm-install from outside every time.
export EXP_CLUSTER_RESOURCE_SET=true

clusterctl init \
  --infrastructure proxmox \
  --ipam in-cluster

echo ""
echo "Providers installed."

# ---- 3. Wait for controllers ------------------------------------------------
echo ""
echo "[3/4] Waiting for CAPMOX controller to be ready..."
kubectl wait --for=condition=Available deployment/capmox-controller-manager \
  -n capmox-system \
  --timeout=120s

echo "Waiting for CAPI controller to be ready..."
kubectl wait --for=condition=Available deployment/capi-controller-manager \
  -n capi-system \
  --timeout=120s

echo "Waiting for kubeadm control plane controller..."
kubectl wait --for=condition=Available deployment/capi-kubeadm-control-plane-controller-manager \
  -n capi-kubeadm-control-plane-system \
  --timeout=120s

echo "Waiting for kubeadm bootstrap controller..."
kubectl wait --for=condition=Available deployment/capi-kubeadm-bootstrap-controller-manager \
  -n capi-kubeadm-bootstrap-system \
  --timeout=120s

# ---- 4. Verify installed versions -------------------------------------------
echo ""
echo "[4/4] Verifying installed provider versions..."
clusterctl version
echo ""
echo "Installed providers:"
kubectl get providers -A 2>/dev/null || \
  kubectl get deployments -A -l cluster.x-k8s.io/provider \
    -o custom-columns='NAMESPACE:.metadata.namespace,NAME:.metadata.name,READY:.status.readyReplicas'

echo ""
echo "============================================="
echo "  Kind bootstrap cluster is READY"
echo "============================================="
echo ""
echo "NEXT STEPS:"
echo "  1. Apply credentials on Kind:"
echo "       kubectl --context kind-${MGMT_CLUSTER_NAME} \\"
echo "         apply -f manifests/01-proxmox-credentials.yaml"
echo ""
echo "  2. Provision the future Proxmox-hosted mgmt cluster:"
echo "       ./scripts/03-provision-new-mgmt.sh"
echo ""
echo "  3. Pivot Kind -> Proxmox mgmt and tear Kind down:"
echo "       ./scripts/04-pivot-to-proxmox.sh"
echo ""
echo "  4. Migrate old v0.7 clusters into the new mgmt (manual, per cluster):"
echo "       see MIGRATION-RUNBOOK.md \"Phase 6 — Migrate old workload clusters\""
echo "       (no script: clusterctl move from v1beta1 source is refused by design)"
