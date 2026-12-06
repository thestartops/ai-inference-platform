#!/usr/bin/env bash
# offline checks for every chart in every environment: helm lint, render, yaml parse.
# with a cluster that has the CRDs (scripts/kind-up.sh), also asks the API server to validate
# every rendered object for dev and prod without creating anything (server-side dry run):
#   scripts/validate.sh                      offline only
#   scripts/validate.sh --server kind-aip-kind
source "$(dirname "$0")/lib.sh"
server_ctx=""; [ "${1:-}" = --server ] && server_ctx="${2:?context name}"
fail=0
"$ROOT/scripts/sync-versions.sh" --check || fail=1
for c in dashboards; do
  helm lint "$ROOT/charts/$c" >/dev/null && helm template "$c" "$ROOT/charts/$c" -n monitoring >/dev/null \
    && echo "ok   charts/$c: lint + render" || { echo "FAIL charts/$c"; fail=1; }
done
db_charts="$ROOT/../ai-inference-platform-db/charts"
if [ -d "$db_charts" ]; then
  for chart in postgres-db redis-db; do
    if helm lint "$db_charts/$chart" >/dev/null &&
       helm template "$chart" "$db_charts/$chart" -n "$chart" >/dev/null; then
      echo "ok   ai-inference-platform-db $chart: lint + render"
    else
      echo "FAIL ai-inference-platform-db $chart"
      fail=1
    fi
  done
  # the other storage path: an existing class instead of the bundled provisioner
  if helm template postgres-db "$db_charts/postgres-db" -n postgres-db --set localStorage.enabled=false \
       --set postgres.storageClassName=standard --set postgres.createSecret=false >/dev/null; then
    echo "ok   ai-inference-platform-db postgres-db: render without local storage"
  else
    echo "FAIL ai-inference-platform-db postgres-db without local storage"
    fail=1
  fi
else
  echo "skip database charts: standalone DB checkout is absent"
fi
# deploy.sh adds this overlay on kind when the litellm-gemini secret exists
# shellcheck disable=SC2046
if helm lint "$ROOT/charts/llm-gateway" $(values_args kind llm-gateway) \
     -f "$ROOT/environments/kind/llm-gateway-gemini.yaml" >/dev/null; then
  echo "ok   kind/llm-gateway + gemini overlay: lint + render"
else
  echo "FAIL kind/llm-gateway + gemini overlay"
  fail=1
fi
for env in kind dev prod; do
  [ "$env" != kind ] && "$ROOT/scripts/infra-values.sh" "$env" --example >/dev/null
  while read -r c; do
    read -r rel chart ns <<<"$c"
    # shellcheck disable=SC2046
    if ! out="$(helm lint "$ROOT/charts/$chart" $(values_args "$env" "$chart") 2>&1)"; then
      echo "LINT FAIL $env/$chart"; echo "$out" | grep -E 'ERROR|error' | head -5; fail=1; continue
    fi
  done < <(charts_for "$env")
  if [ "$env" != kind ] && ! helm lint "$ROOT/gitops/apps" -f "$ROOT/gitops/apps/versions.yaml" -f "$ROOT/gitops/apps/values-$env.yaml" \
       --set env="$env" --set repoURL=https://example.invalid/x.git >/dev/null 2>&1; then
    echo "LINT FAIL $env/gitops"; fail=1
  fi
  "$ROOT/scripts/render.sh" "$env" >/dev/null || { echo "RENDER FAIL $env"; fail=1; continue; }
  for f in "$ROOT"/out/"$env"/*.yaml; do yq -e '.' < "$f" >/dev/null || { echo "YAML FAIL $f"; fail=1; }; done
  echo "ok   $env: lint + render + yaml"
  if [ -n "$server_ctx" ] && [ "$env" != kind ]; then
    while read -r c; do
      read -r rel chart ns <<<"$c"
      kubectl --context "$server_ctx" get namespace "$ns" >/dev/null 2>&1 || die "namespace $ns missing on $server_ctx: run scripts/deploy.sh kind first"
      if ! out="$(kubectl --context "$server_ctx" apply --dry-run=server -n "$ns" -f "$ROOT/out/$env/$chart.yaml" 2>&1)"; then
        echo "SERVER FAIL $env/$chart"; echo "$out" | grep -iE 'error|invalid|unknown' | head -8; fail=1
      else
        echo "ok   $env/$chart: server-side dry run ($(echo "$out" | wc -l) objects)"
      fi
    done < <(charts_for "$env")
  fi
done
[ "$fail" = 0 ] && echo "all checks passed" || { echo "checks FAILED"; exit 1; }
