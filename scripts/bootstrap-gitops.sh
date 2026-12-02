#!/usr/bin/env bash
# installs argo cd on one cluster and hands it the root app of that environment. after this,
# changes reach the cluster through git only. the root app comes from the private infra repo
# (gitops/<env>/root-app.yaml, written by its scripts/infra-values.sh), because it holds azure ids.
#   scripts/bootstrap-gitops.sh dev --context <aks context> --root ../ai-inference-platform-infra/gitops/dev/root-app.yaml
source "$(dirname "$0")/lib.sh"
env="${1:-}"; need_env "$env"; shift
[ "$env" = kind ] && die "kind is deployed with scripts/deploy.sh"
ctx=""; root=""
while [ $# -gt 0 ]; do
  case "$1" in
    --context) ctx="${2:?context}"; shift 2 ;;
    --root) root="${2:?root app file}"; shift 2 ;;
    *) die "unknown argument $1" ;;
  esac
done
[ -n "$ctx" ] || die "pass --context explicitly: this script never trusts the current kubectl context"
[ -f "$root" ] || die "root app not found: $root"
grep -q 'OWNER\|from-terraform' "$root" && die "$root still has placeholders: rerun infra-values.sh in the infra repo after terraform apply"
yq -e '.kind == "Application" and .spec.source.path == "gitops/apps"' < "$root" >/dev/null || die "$root is not a root app for gitops/apps"
k="kubectl --context $ctx"; h="helm --kube-context $ctx"

say "argo cd chart $ARGOCD_CHART_VERSION"
$h upgrade --install argocd argo-cd --repo "$ARGOCD_REPO" --version "$ARGOCD_CHART_VERSION" \
  -n argocd --create-namespace -f "$ROOT/platform/argocd.yaml" --wait --timeout 10m >/dev/null

say "grafana admin secret (made once, never in git)"
ensure_grafana_admin "$k"

say "root app $(yq -r '.metadata.name' < "$root")"
$k apply -f "$root" >/dev/null

say "done. watch the waves:  $k -n argocd get applications -w"
say "ui:  $k -n argocd port-forward svc/argocd-server 8080:443   (user admin)"
say "password:  $k -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d"
say "grafana:  $k -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80   (user admin)"
say "password:  $k -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d"
