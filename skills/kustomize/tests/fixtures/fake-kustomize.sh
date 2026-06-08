#!/usr/bin/env bash
# fake-kustomize.sh — stand-in for `kustomize` used when no real kustomize or
# kubectl is available in CI. Emits a canned rendered manifest for the dev
# overlay so the dispatcher's build/validate/empty-check logic is exercised.
set -euo pipefail
if [[ "${1:-}" == "build" ]]; then
    cat <<'YAML'
apiVersion: v1
kind: Namespace
metadata:
  name: cluster-addons
  labels:
    app.kubernetes.io/part-of: cluster-addons
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: dev-sample-addon
  namespace: cluster-addons
  labels:
    app.kubernetes.io/part-of: cluster-addons
spec:
  replicas: 1
YAML
    exit 0
fi
echo "fake-kustomize: only 'build' is stubbed" >&2
exit 64
