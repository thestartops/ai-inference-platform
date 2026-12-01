#!/usr/bin/env bash
# renders the final kubernetes yaml of our four charts for one environment into out/<env>/.
# this is the file to read when you want to see exactly what prod runs, value by value.
#   scripts/render.sh prod
source "$(dirname "$0")/lib.sh"
env="${1:-}"; need_env "$env"
[ "$env" != kind ] && [ ! -f "$(infra_dir "$env")/vllm.yaml" ] && "$ROOT/scripts/infra-values.sh" "$env" --example >/dev/null
mkdir -p "$ROOT/out/$env"
rm -f "$ROOT/out/$env/"*.yaml
while read -r c; do
  read -r rel chart ns <<<"$c"
  # shellcheck disable=SC2046
  helm template "$rel" "$ROOT/charts/$chart" -n "$ns" $(values_args "$env" "$chart") > "$ROOT/out/$env/$chart.yaml"
  printf '%-16s %3s objects  -> out/%s/%s.yaml\n' "$chart" "$(grep -c '^kind:' "$ROOT/out/$env/$chart.yaml")" "$env" "$chart"
done < <(charts_for "$env")
# what argo cd will create for this environment (kind is deployed by script, not argo cd)
if [ "$env" != kind ]; then
  helm template "aip-$env" "$ROOT/gitops/apps" -f "$ROOT/gitops/apps/versions.yaml" -f "$ROOT/gitops/apps/values-$env.yaml" \
    --set env="$env" --set repoURL=https://example.invalid/ai-inference-platform.git > "$ROOT/out/$env/gitops.yaml"
  printf '%-16s %3s apps     -> out/%s/gitops.yaml\n' gitops "$(grep -c '^kind: Application' "$ROOT/out/$env/gitops.yaml")" "$env"
fi
