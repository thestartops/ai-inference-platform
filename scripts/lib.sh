# shared by every script. source it, don't run it.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../platform/versions.env
source "$ROOT/platform/versions.env"
KIND_CLUSTER="${KIND_CLUSTER:-aip-kind}"

die() { echo "error: $*" >&2; exit 1; }
say() { echo "== $*"; }

need_env() {
  case "${1:-}" in kind|stage|prod) ;; *) die "environment must be kind, stage or prod (got '${1:-}')" ;; esac
}

# our charts: release name, chart folder, namespace. order = deploy order
CHARTS=(
  "api-gateway api-gateway gateway"
  "llm-gateway llm-gateway llm-gateway"
  "vllm-llama vllm models"
  "pool-llama inference-pool models"
)

# component switches of one environment: gitops/apps/values-<env>.yaml over gitops/apps/values.yaml.
# argo cd reads the same files, so both deploy paths install the same set
component_on() {
  local env="$1" name="$2" v
  # piped, not passed as paths: snap-packaged yq can't open files under hidden folders, and a read
  # error must stop the script rather than quietly switch a component off
  v="$({ cat "$ROOT/gitops/apps/values.yaml"; echo '---'; cat "$ROOT/gitops/apps/values-$env.yaml"; } \
        | yq ea '. as $i ireduce ({}; . * $i) | .components.'"$name" -)" || die "cannot read components for $env"
  case "$v" in
    true) return 0 ;;
    false) return 1 ;;
    *) die "components.$name in gitops/apps/values-$env.yaml is '$v', want true or false" ;;
  esac
}

# our charts in one environment, in deploy order (the inference pool only where it is switched on)
charts_for() {
  local env="$1" c
  for c in "${CHARTS[@]}"; do
    [[ "$c" == "pool-llama "* ]] && ! component_on "$env" inferencePool && continue
    echo "$c"
  done
}

# helm values from terraform outputs. the real ones live in the private infra repo
# (INFRA_VALUES_DIR=<infra repo>/generated/<env>); without it, render uses placeholders in out/
infra_dir() { echo "${INFRA_VALUES_DIR:-$ROOT/out/$1/infra}"; }

# values for one chart in one env: chart defaults, then the env file, then terraform outputs (if any)
values_args() {
  local env="$1" chart="$2" args=() infra
  infra="$(infra_dir "$env")"
  [ -f "$ROOT/environments/$env/$chart.yaml" ] && args+=(-f "$ROOT/environments/$env/$chart.yaml")
  [ -f "$infra/$chart.yaml" ] && args+=(-f "$infra/$chart.yaml")
  echo "${args[@]}"
}
