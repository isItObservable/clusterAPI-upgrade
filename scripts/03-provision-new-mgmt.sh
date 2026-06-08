#!/usr/bin/env bash
# =============================================================================
# 03-provision-new-mgmt.sh — Phase 3 of the CAPMOX migration.
#
# Apply manifests/10-future-mgmt-cluster.yaml on the Kind BOOTSTRAP cluster to
# provision the cluster that will become the new Proxmox-hosted management
# cluster. Then Cilium, then 'clusterctl init' ON that new cluster, then the
# credentials Secret — so it's ready to receive the pivot in Phase 4.
#
# Prerequisites:
#   - scripts/02-setup-new-mgmt.sh has been run (Kind is up)
#   - manifests/01-proxmox-credentials.yaml applied on Kind
#   - manifests/10-future-mgmt-cluster.yaml filled in with real values
#     (MGMT_VIP_ADDRESS, IP range, sourceNode, templateID)
# =============================================================================
set -euo pipefail

KIND_CONTEXT="kind-capmox-mgmt-v08"
MGMT_CLUSTER_NAME="capmox-mgmt-prod"
MGMT_KUBECONFIG="${HOME}/.kube/${MGMT_CLUSTER_NAME}.kubeconfig"
NAMESPACE="default"

# EDIT THIS — dedicated VIP for the management cluster (must match
# spec.controlPlaneEndpoint.host in manifests/10-future-mgmt-cluster.yaml)
MGMT_VIP="<MGMT_VIP_ADDRESS>"

echo "============================================="
echo "  Phase 3 — Provision the future Proxmox-hosted mgmt"
echo "============================================="

# ---- Sanity --------------------------------------------------------------
if [ "${MGMT_VIP}" = "<MGMT_VIP_ADDRESS>" ]; then
  echo "ERROR: edit MGMT_VIP at the top of this script first."
  exit 1
fi

kubectl --context "${KIND_CONTEXT}" cluster-info > /dev/null 2>&1 || {
  echo "ERROR: Kind bootstrap cluster ${KIND_CONTEXT} is not reachable."
  echo "       Run scripts/02-setup-new-mgmt.sh first."
  exit 1
}

kubectl --context "${KIND_CONTEXT}" get secret proxmox-credentials \
  -n "${NAMESPACE}" > /dev/null 2>&1 || {
  echo "ERROR: proxmox-credentials Secret missing on Kind."
  echo "       Apply it first:"
  echo "         kubectl --context ${KIND_CONTEXT} apply -f manifests/01-proxmox-credentials.yaml"
  exit 1
}

# ---- 1/7  Render Cilium + create ConfigMap + CRS on Kind -----------------
# Addons for the new cluster are installed via CAPI's ClusterResourceSet
# instead of a manual `helm install` from this script. CRS watches the
# Cluster object and applies the ConfigMap to the workload cluster the
# moment ControlPlaneInitialized flips True. No node-IP / kubeconfig
# gymnastics, no race with kube-vip, no ordering bugs.
echo ""
echo "[1/7] Preparing Cilium ClusterResourceSet on Kind..."
if ! kubectl --context "${KIND_CONTEXT}" get crd \
       clusterresourcesets.addons.cluster.x-k8s.io >/dev/null 2>&1; then
  echo "ERROR: ClusterResourceSet CRD missing on Kind."
  echo "       Re-run scripts/02-setup-new-mgmt.sh — it now sets"
  echo "       EXP_CLUSTER_RESOURCE_SET=true before clusterctl init."
  exit 1
fi

helm repo add cilium https://helm.cilium.io/ >/dev/null 2>&1 || true
helm repo update >/dev/null

CILIUM_RENDERED="$(mktemp -t cilium.XXXXXX.yaml)"
helm template cilium cilium/cilium --version 1.16.5 \
  --namespace kube-system \
  --set kubeProxyReplacement=true \
  --set k8sServiceHost="${MGMT_VIP}" \
  --set k8sServicePort=6443 \
  --set ipam.mode=kubernetes \
  --set hubble.enabled=true \
  --set hubble.relay.enabled=true \
  --set hubble.ui.enabled=true \
  --set operator.replicas=1 \
  > "${CILIUM_RENDERED}"

echo "       Rendered Cilium to ${CILIUM_RENDERED} ($(wc -l < "${CILIUM_RENDERED}") lines)"

# Wrap rendered Cilium YAML in a ConfigMap (CRS reads from ConfigMaps/Secrets)
kubectl --context "${KIND_CONTEXT}" -n "${NAMESPACE}" \
  create configmap cilium-installer \
  --from-file=cilium.yaml="${CILIUM_RENDERED}" \
  --dry-run=client -o yaml | \
  kubectl --context "${KIND_CONTEXT}" apply -f -

# Apply the CRS itself
kubectl --context "${KIND_CONTEXT}" apply -f manifests/20-cilium-crs.yaml

rm -f "${CILIUM_RENDERED}"

# ---- 2/7  Apply the future mgmt cluster manifest on Kind -----------------
echo ""
echo "[2/7] Applying manifests/10-future-mgmt-cluster.yaml on Kind..."
kubectl --context "${KIND_CONTEXT}" \
  apply -f manifests/10-future-mgmt-cluster.yaml

# ---- 3/7  Wait for kubeconfig Secret (for later steps) -------------------
echo ""
echo "[3/7] Waiting for ${MGMT_CLUSTER_NAME}-kubeconfig Secret..."
for i in $(seq 1 60); do
  if kubectl --context "${KIND_CONTEXT}" get secret \
       "${MGMT_CLUSTER_NAME}-kubeconfig" -n "${NAMESPACE}" >/dev/null 2>&1; then
    echo "       Kubeconfig Secret exists."
    break
  fi
  sleep 5
done

# ---- 4/7  Grab the new cluster's kubeconfig ------------------------------
echo ""
echo "[4/7] Retrieving kubeconfig for ${MGMT_CLUSTER_NAME}..."
mkdir -p "$(dirname "${MGMT_KUBECONFIG}")"
clusterctl --kubeconfig-context "${KIND_CONTEXT}" \
  get kubeconfig "${MGMT_CLUSTER_NAME}" > "${MGMT_KUBECONFIG}"
chmod 600 "${MGMT_KUBECONFIG}"
echo "       Saved to ${MGMT_KUBECONFIG}"

# ---- 5/7  Wait for cluster Available=true -------------------------------
# Full chain here:
#   - kubeadm init completes on CP VM → ControlPlaneInitialized flips True
#   - CRS controller detects ControlPlaneInitialized → applies cilium-installer
#   - Cilium DS rolls out → Nodes flip Ready
#   - kubelet posts providerID (via {{ ds.meta_data.instance_id }}) →
#     CAPI machine-controller mirrors to Machine.spec.providerID →
#     NodeHealthy flips True
#   - Cluster.status.conditions[Available] flips True (v1beta2 roll-up of
#     ControlPlaneAvailable + WorkersAvailable + InfrastructureReady)
#
# NOTE: v1beta2 renamed `ControlPlaneReady` → `ControlPlaneAvailable`, and
# adds a top-level `Available` condition that rolls up CP + workers + infra.
# kubectl wait looks at the live conditions (not the deprecated v1beta1
# view), so we use the new names here.
echo ""
echo "[5/7] Waiting for ${MGMT_CLUSTER_NAME} Available=true..."
echo "       (CRS auto-installs Cilium in the background; no manual helm needed)"
kubectl --context "${KIND_CONTEXT}" wait cluster "${MGMT_CLUSTER_NAME}" \
  -n "${NAMESPACE}" \
  --for=condition=Available --timeout=15m || {
  echo ""
  echo "ERROR: Cluster Available didn't become True."
  echo "       Debug:"
  echo "         kubectl --context ${KIND_CONTEXT} describe cluster ${MGMT_CLUSTER_NAME}"
  echo "         kubectl --context ${KIND_CONTEXT} get clusterresourcesetbinding -A"
  echo "         kubectl --kubeconfig ${MGMT_KUBECONFIG} get nodes"
  echo "         kubectl --kubeconfig ${MGMT_KUBECONFIG} -n kube-system get pods"
  exit 1
}

# ---- 6/7  clusterctl init on the NEW mgmt cluster ------------------------
# This makes the pivot work: destination must have CAPI + CAPMOX providers
# installed BEFORE 'clusterctl move' runs against it.
#
# EXP_CLUSTER_RESOURCE_SET=true must ALSO be set here, not just on Kind —
# otherwise the CRS controller stops running after the pivot and future
# workload clusters provisioned via this mgmt won't auto-install Cilium.
echo ""
echo "[6/7] Running 'clusterctl init' ON the new Proxmox-hosted mgmt cluster..."
KUBECONFIG="${MGMT_KUBECONFIG}" \
EXP_CLUSTER_RESOURCE_SET=true \
  clusterctl init \
    --infrastructure proxmox \
    --ipam in-cluster

echo "       Waiting for CAPMOX controller on the new mgmt..."
kubectl --kubeconfig "${MGMT_KUBECONFIG}" \
  wait deployment/capmox-controller-manager \
  -n capmox-system --for=condition=Available --timeout=3m

echo "       Waiting for CAPI core controller..."
kubectl --kubeconfig "${MGMT_KUBECONFIG}" \
  wait deployment/capi-controller-manager \
  -n capi-system --for=condition=Available --timeout=3m

echo "       Verifying EXP_CLUSTER_RESOURCE_SET=true on the new mgmt..."
CRS_ENABLED=$(kubectl --kubeconfig "${MGMT_KUBECONFIG}" -n capi-system \
  get deploy capi-controller-manager \
  -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="EXP_CLUSTER_RESOURCE_SET")].value}' \
  2>/dev/null || true)
if [ "${CRS_ENABLED}" = "true" ]; then
  echo "       CRS feature gate enabled."
else
  echo "       CRS feature gate not detected in deployment env — patching..."
  kubectl --kubeconfig "${MGMT_KUBECONFIG}" -n capi-system \
    set env deploy/capi-controller-manager EXP_CLUSTER_RESOURCE_SET=true
  kubectl --kubeconfig "${MGMT_KUBECONFIG}" -n capi-system \
    rollout status deploy/capi-controller-manager --timeout=2m
fi

# ---- 7/7  Apply credentials Secret on the new mgmt -----------------------
echo ""
echo "[7/7] Applying proxmox-credentials Secret on the new mgmt..."
kubectl --kubeconfig "${MGMT_KUBECONFIG}" \
  apply -f manifests/01-proxmox-credentials.yaml

kubectl --kubeconfig "${MGMT_KUBECONFIG}" get secret -A \
  -l platform.ionos.com/secret-type=proxmox-credentials

echo ""
echo "============================================="
echo "  ${MGMT_CLUSTER_NAME} is READY to receive the pivot"
echo "  Kubeconfig:  ${MGMT_KUBECONFIG}"
echo "  Mgmt VIP:    ${MGMT_VIP}"
echo "============================================="
echo ""
echo "NEXT: ./scripts/04-pivot-to-proxmox.sh"
