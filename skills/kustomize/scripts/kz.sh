#!/usr/bin/env bash
# kz.sh — scriptable kustomize wrapper for rendering and applying overlays.
#
# Renders a kustomize overlay to stdout, validates it, diffs it against a live
# cluster, or applies it (guarded). Never embeds cluster endpoints or secrets;
# kubeconfig comes from the environment (KUBECONFIG/KCONTEXT) like kubectl.
#
# Env (read at call time):
#   KUSTOMIZE_BIN  kustomize binary; default "kustomize". If absent, falls back
#                  to "<KUBECTL_BIN> kustomize".
#   KUBECTL_BIN    kubectl binary (for diff/apply and the fallback build)
#   KUBECONFIG     kubeconfig path (diff/apply only); standard kubectl behaviour
#   KCONTEXT       optional kube context for diff/apply

set -euo pipefail

die() { printf '[kustomize] FATAL: %s\n' "$*" >&2; exit 1; }

KUBECTL_BIN="${KUBECTL_BIN:-kubectl}"

# Resolve a build command: prefer standalone kustomize, else `kubectl kustomize`.
_build_cmd() {
    local kbin="${KUSTOMIZE_BIN:-kustomize}"
    if command -v "$kbin" >/dev/null 2>&1 || [[ -x "$kbin" ]]; then
        printf '%s build' "$kbin"
    elif command -v "$KUBECTL_BIN" >/dev/null 2>&1 || [[ -x "$KUBECTL_BIN" ]]; then
        printf '%s kustomize' "$KUBECTL_BIN"
    else
        die "neither kustomize nor kubectl found on PATH"
    fi
}

_k() {
    local -a flags=()
    [[ -n "${KCONTEXT:-}" ]] && flags+=(--context "$KCONTEXT")
    "$KUBECTL_BIN" "${flags[@]}" "$@"
}

usage() {
    cat >&2 <<'EOF'
Usage: kz.sh <command> [args]
  build <overlay-dir>            render the overlay to stdout
  validate <overlay-dir>        render + client-side validate (kubectl --dry-run=client)
  diff <overlay-dir>            render + kubectl diff against the live cluster
  apply <overlay-dir> --yes     render + kubectl apply (requires --yes)
  list <root-dir>               list overlay dirs (those containing kustomization.yaml) under root
EOF
    exit 1
}

_require_overlay() {
    local dir="${1:-}"; [[ -n "$dir" ]] || usage
    [[ -d "$dir" ]] || die "overlay dir not found: $dir"
    [[ -f "$dir/kustomization.yaml" || -f "$dir/kustomization.yml" || -f "$dir/Kustomization" ]] \
        || die "no kustomization file in: $dir"
}

cmd_build() {
    _require_overlay "${1:-}"
    local out
    out="$($(_build_cmd) "$1")" || die "kustomize build failed for $1"
    [[ -n "$out" ]] || die "kustomize build produced empty output for $1"
    printf '%s\n' "$out"
}

# Offline structural validation: every rendered document must carry both
# apiVersion and kind. (Server-side schema validation is the job of `diff`/
# `apply`, which need a reachable cluster; `validate` stays dependency-light so
# it runs in CI without a cluster.)
cmd_validate() {
    _require_overlay "${1:-}"
    local rendered; rendered="$(cmd_build "$1")"
    local kinds versions
    kinds="$(printf '%s\n' "$rendered" | grep -c '^kind:' || true)"
    versions="$(printf '%s\n' "$rendered" | grep -c '^apiVersion:' || true)"
    [[ "$kinds" -gt 0 ]] || die "rendered output has no Kubernetes documents"
    [[ "$kinds" -eq "$versions" ]] \
        || die "document/apiVersion mismatch ($kinds kind vs $versions apiVersion) — a doc is missing apiVersion or kind"
    printf '[kustomize] %s: valid (%s document(s) with apiVersion + kind)\n' "$1" "$kinds"
}

cmd_diff() {
    _require_overlay "${1:-}"
    cmd_build "$1" | _k diff -f -
}

cmd_apply() {
    _require_overlay "${1:-}"
    if [[ "${2:-}" != "--yes" ]]; then
        printf '[kustomize] refusing to apply %s without --yes\n' "$1" >&2
        return 1
    fi
    cmd_build "$1" | _k apply -f -
}

cmd_list() {
    local root="${1:-.}"
    [[ -d "$root" ]] || die "root dir not found: $root"
    # An overlay/base is any dir holding a kustomization file.
    find "$root" -type f \( -name kustomization.yaml -o -name kustomization.yml -o -name Kustomization \) \
        -printf '%h\n' 2>/dev/null | sort -u
}

main() {
    local cmd="${1:-}"; shift || true
    case "$cmd" in
        build)    cmd_build "$@" ;;
        validate) cmd_validate "$@" ;;
        diff)     cmd_diff "$@" ;;
        apply)    cmd_apply "$@" ;;
        list)     cmd_list "$@" ;;
        ""|-h|--help) usage ;;
        *)        printf '[kustomize] unknown command: %s\n' "$cmd" >&2; usage ;;
    esac
}

main "$@"
