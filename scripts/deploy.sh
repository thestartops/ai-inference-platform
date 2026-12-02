#!/usr/bin/env bash
# deploys the whole platform to one cluster, in dependency order. safe to run again (helm upgrade).
# kind always uses this. dev and prod normally use argo cd (scripts/bootstrap-gitops.sh); this is
# the same set, read from the same switches (gitops/apps/values-<env>.yaml), for when argo cd is down.
#   scripts/deploy.sh kind  --context kind-aip-kind
#   INFRA_VALUES_DIR=../ai-inference-platform-infra/generated/dev scripts/deploy.sh dev --context <aks context>
# dev and prod were rendered and server-validated, never deployed by this script yet.
source "$(dirname "$0")/lib.sh"
env="${1:-}"; need_env "$env"; shift
ctx=""; [ "${1:-}" = --context ] && ctx="${2:?context}"
need_cluster_ctx "$env" "$ctx"
k="kubectl --context $ctx"; h="helm --kube-context $ctx"

on() { component_on "$env" "$1"; }

if [ "$env" != kind ]; then
  infra="$(infra_dir "$env")"
  [ -f "$infra/vllm.yaml" ] && ! grep -q from-terraform "$infra/"*.yaml \
    || die "no terraform values for $env: set INFRA_VALUES_DIR to <infra repo>/generated/$env (its scripts/infra-values.sh writes it after apply)"
  grep -q SET-COMMIT "$ROOT/environments/$env/vllm.yaml" && die "environments/$env/vllm.yaml still says SET-COMMIT: put the weights commit you uploaded"
fi

say "namespaces"
for ns in gateway llm-gateway models monitoring; do
  $k create namespace "$ns" --dry-run=client -o yaml | $k apply -f - >/dev/null
done
# pod security admission: warn and audit at restricted, enforce nothing yet. on kind all three pass
# baseline; restricted flags litellm and the engine (runAsNonRoot). monitoring is left out: the node
# exporter needs host access. argo cd creates these namespaces on aks, so it does not set the labels
for ns in gateway llm-gateway models; do
  $k label --overwrite namespace "$ns" pod-security.kubernetes.io/warn=restricted \
    pod-security.kubernetes.io/audit=restricted >/dev/null
done
ensure_grafana_admin "$k"

if on inferencePool; then
  say "1. InferencePool CRD $GAIE_VERSION"
  $k apply --server-side -f "$ROOT/platform/crds/gateway-api-inference-extension-$GAIE_VERSION.yaml" >/dev/null
fi
if [ "$env" = kind ]; then
  # aks brings this CRD with the key vault secrets provider addon; kind needs it to accept the dev/prod dry run
  $k apply --server-side -f "$ROOT/platform/crds/secrets-store-csi-secretproviderclasses-v1.6.2.yaml" >/dev/null
fi

eg_values=(-f "$ROOT/platform/envoy-gateway.yaml")
on aiGateway && eg_values+=(-f "$ROOT/platform/envoy-gateway-ai-extension.yaml")
say "2. envoy gateway $ENVOY_GATEWAY_VERSION (no --wait: with the ai gateway it needs that rbac from step 3)"
$h upgrade --install eg "$ENVOY_GATEWAY_CHART" --version "$ENVOY_GATEWAY_VERSION" \
  -n envoy-gateway-system --create-namespace "${eg_values[@]}" >/dev/null

if on aiGateway; then
  say "3. envoy ai gateway $AI_GATEWAY_VERSION (InferencePool support for envoy gateway)"
  $h upgrade --install aieg-crd "$AI_GATEWAY_CRDS_CHART" --version "$AI_GATEWAY_VERSION" -n envoy-ai-gateway-system --create-namespace >/dev/null
  $h upgrade --install aieg "$AI_GATEWAY_CHART" --version "$AI_GATEWAY_VERSION" -n envoy-ai-gateway-system --create-namespace --wait --timeout 5m >/dev/null
fi
$k -n envoy-gateway-system rollout status deploy/envoy-gateway --timeout=5m >/dev/null

if on certManager; then
  say "4. cert-manager $CERT_MANAGER_VERSION"
  $h upgrade --install cert-manager "$CERT_MANAGER_CHART" --version "$CERT_MANAGER_VERSION" \
    -n cert-manager --create-namespace -f "$ROOT/platform/cert-manager.yaml" --wait --timeout 5m >/dev/null
fi

if on keda; then
  say "5. keda $KEDA_VERSION"
  helm repo add kedacore "$KEDA_REPO" --force-update >/dev/null
  $h upgrade --install keda kedacore/keda --version "$KEDA_VERSION" -n keda --create-namespace \
    -f "$ROOT/platform/keda.yaml" --wait --timeout 5m >/dev/null
fi

say "6. kube-prometheus-stack $KUBE_PROMETHEUS_STACK_VERSION"
$h upgrade --install kube-prometheus-stack "$KUBE_PROMETHEUS_STACK_CHART" --version "$KUBE_PROMETHEUS_STACK_VERSION" \
  -n monitoring -f "$ROOT/platform/kube-prometheus-stack.yaml" -f "$ROOT/environments/$env/platform/kube-prometheus-stack.yaml" \
  --wait --timeout 10m >/dev/null

if on gpu; then
  say "7. nvidia device plugin $NVIDIA_DEVICE_PLUGIN_VERSION and dcgm exporter $DCGM_EXPORTER_VERSION (gpu nodes only)"
  helm repo add nvdp "$NVIDIA_DEVICE_PLUGIN_REPO" --force-update >/dev/null
  $h upgrade --install nvdp nvdp/nvidia-device-plugin --version "$NVIDIA_DEVICE_PLUGIN_VERSION" \
    -n kube-system -f "$ROOT/platform/nvidia-device-plugin.yaml" >/dev/null
  # after kube-prometheus-stack: it brings the ServiceMonitor crd
  helm repo add dcgm "$DCGM_EXPORTER_REPO" --force-update >/dev/null
  $h upgrade --install dcgm dcgm/dcgm-exporter --version "$DCGM_EXPORTER_VERSION" \
    -n monitoring -f "$ROOT/platform/dcgm-exporter.yaml" >/dev/null
fi
if [ "$env" = kind ]; then
  say "7. kind: dev secrets, postgres and redis"
  if ! $k -n llm-gateway get secret litellm-secrets >/dev/null 2>&1; then
    pg="$(openssl rand -hex 16)"
    $k -n llm-gateway create secret generic postgres-dev --from-literal=password="$pg" >/dev/null
    $k -n llm-gateway create secret generic litellm-secrets \
      --from-literal=master-key="sk-$(openssl rand -hex 24)" \
      --from-literal=salt-key="$(openssl rand -hex 24)" \
      --from-literal=database-url="postgresql://litellm:$pg@postgres.llm-gateway.svc.cluster.local:5432/litellm" >/dev/null
  fi
  $k apply -f "$ROOT/environments/kind/dev-deps.yaml" >/dev/null
  $k -n llm-gateway rollout status statefulset/postgres --timeout=5m >/dev/null
fi

if on dashboards; then
  say "8. grafana dashboards"
  $h upgrade --install dashboards "$ROOT/charts/dashboards" -n monitoring >/dev/null
fi

while read -r c; do
  read -r rel chart ns <<<"$c"
  say "9. $chart -> $ns"
  # shellcheck disable=SC2046
  $h upgrade --install "$rel" "$ROOT/charts/$chart" -n "$ns" $(values_args "$env" "$chart") --wait --timeout 15m >/dev/null
done < <(charts_for "$env")
say "done. $( [ "$env" = kind ] && echo "test it: scripts/smoke-test.sh --context $ctx" )"
