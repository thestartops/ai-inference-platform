#!/usr/bin/env bash
# renders the final kubernetes yaml of our four charts for one environment into out/<env>/.
# this is the file to read when you want to see exactly what prod runs, value by value.
#   scripts/render.sh prod
source "$(dirname "$0")/lib.sh"
env="${1:-}"; need_env "$env"
[ "$env" != kind ] && [ ! -f "$ROOT/out/$env/infra/vllm.yaml" ] && "$ROOT/scripts/infra-values.sh" "$env" --example >/dev/null
mkdir -p "$ROOT/out/$env"
for c in "${CHARTS[@]}"; do
  read -r rel chart ns <<<"$c"
  # shellcheck disable=SC2046
  helm template "$rel" "$ROOT/charts/$chart" -n "$ns" $(values_args "$env" "$chart") > "$ROOT/out/$env/$chart.yaml"
  printf '%-16s %3s objects  -> out/%s/%s.yaml\n' "$chart" "$(grep -c '^kind:' "$ROOT/out/$env/$chart.yaml")" "$env" "$chart"
done
