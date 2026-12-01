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

# values for one chart in one env: chart defaults, then the env file, then terraform outputs (if any)
values_args() {
  local env="$1" chart="$2" args=()
  [ -f "$ROOT/environments/$env/$chart.yaml" ] && args+=(-f "$ROOT/environments/$env/$chart.yaml")
  [ -f "$ROOT/out/$env/infra/$chart.yaml" ] && args+=(-f "$ROOT/out/$env/infra/$chart.yaml")
  echo "${args[@]}"
}
