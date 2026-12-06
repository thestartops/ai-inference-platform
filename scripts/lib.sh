# shared by every script. source it, don't run it.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../platform/versions.env
source "$ROOT/platform/versions.env"
KIND_CLUSTER="${KIND_CLUSTER:-aip-kind}"

die() { echo "error: $*" >&2; exit 1; }
say() { echo "== $*"; }

need_env() {
  case "${1:-}" in kind|dev|prod) ;; *) die "environment must be kind, dev or prod (got '${1:-}')" ;; esac
}

# namespaces per environment. the same names as the charts' values.yaml and gitops/apps/values.yaml;
# dev keeps the names terraform bound its workload identity to (gitops/apps/values-dev.yaml)
select_namespaces() {
  EDGE_NAMESPACE=envoy-proxies
  LITELLM_NAMESPACE=litellm-gateway
  MODEL_NAMESPACE=model-serving
  POSTGRES_NAMESPACE=postgres-db
  REDIS_NAMESPACE=redis-db
  if [ "$1" = dev ]; then
    EDGE_NAMESPACE=gateway
    LITELLM_NAMESPACE=llm-gateway
    MODEL_NAMESPACE=models
  fi
}

# our charts: release name, chart folder, which namespace (edge, litellm or models). order = deploy order
CHARTS=(
  "api-gateway api-gateway edge"
  "llm-gateway llm-gateway litellm"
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
  select_namespaces "$env"
  for c in "${CHARTS[@]}"; do
    [[ "$c" == "pool-llama "* ]] && ! component_on "$env" inferencePool && continue
    case "${c##* }" in
      edge) echo "${c% *} $EDGE_NAMESPACE" ;;
      litellm) echo "${c% *} $LITELLM_NAMESPACE" ;;
      models) echo "${c% *} $MODEL_NAMESPACE" ;;
    esac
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

# grafana's admin login: one random password per cluster, kept in a secret that no chart and no git
# file owns (platform/kube-prometheus-stack.yaml points grafana at it). made only if it is missing,
# so a rerun never changes a password grafana already stored on its first start
ensure_grafana_admin() {
  local k="$1"
  $k create namespace monitoring --dry-run=client -o yaml | $k apply -f - >/dev/null
  $k -n monitoring get secret grafana-admin >/dev/null 2>&1 && return 0
  $k -n monitoring create secret generic grafana-admin --from-literal=admin-user=admin \
    --from-literal=admin-password="$(head -c 24 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 24)" >/dev/null
}

# dev and prod scripts must never land on the laptop cluster by accident (make used to default
# CTX to kind for every ENV). an aks context name never starts with kind-
need_cluster_ctx() {
  local env="$1" ctx="$2"
  [ -n "$ctx" ] || die "pass --context explicitly: these scripts never trust the current kubectl context"
  case "$env:$ctx" in
    kind:kind-*) ;;
    kind:*) die "env kind needs a kind context (kind-aip-kind), got $ctx" ;;
    *:kind-*) die "env $env needs the aks context, got the kind cluster $ctx" ;;
  esac
}
