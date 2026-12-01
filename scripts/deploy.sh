#!/usr/bin/env bash
# deploys the whole platform to one cluster, in dependency order. safe to run again (helm upgrade).
#   scripts/deploy.sh kind  --context kind-aip-kind
#   scripts/deploy.sh stage --context <aks context>     after terraform apply + scripts/infra-values.sh stage
#   scripts/deploy.sh prod  --context <aks context>     same, plus images mirrored (scripts/mirror-images.sh)
# stage and prod were rendered and server-validated, never deployed by this script yet.
source "$(dirname "$0")/lib.sh"
env="${1:-}"; need_env "$env"; shift
ctx=""; [ "${1:-}" = --context ] && ctx="${2:?context}"
[ -n "$ctx" ] || die "pass --context explicitly: this script never trusts the current kubectl context"
k="kubectl --context $ctx"; h="helm --kube-context $ctx"

if [ "$env" != kind ]; then
  [ -f "$ROOT/out/$env/infra/vllm.yaml" ] && ! grep -q from-terraform "$ROOT/out/$env/infra/"*.yaml \
    || die "out/$env/infra has placeholders or is missing: run scripts/infra-values.sh $env after terraform apply"
  grep -q SET-COMMIT "$ROOT/environments/$env/vllm.yaml" && die "environments/$env/vllm.yaml still says SET-COMMIT: put the weights commit you uploaded"
fi

say "namespaces"
for ns in gateway llm-gateway models monitoring; do
  $k create namespace "$ns" --dry-run=client -o yaml | $k apply -f - >/dev/null
done

say "1. InferencePool CRD $GAIE_VERSION"
$k apply --server-side -f "$ROOT/platform/crds/gateway-api-inference-extension-$GAIE_VERSION.yaml" >/dev/null
if [ "$env" = kind ]; then
  # aks brings this CRD with the key vault secrets provider addon; kind needs it to accept the stage/prod dry run
  $k apply --server-side -f "$ROOT/platform/crds/secrets-store-csi-secretproviderclasses-v1.6.2.yaml" >/dev/null
fi

say "2. envoy gateway $ENVOY_GATEWAY_VERSION (no --wait: it needs the ai gateway's rbac from step 3)"
$h upgrade --install eg "$ENVOY_GATEWAY_CHART" --version "$ENVOY_GATEWAY_VERSION" \
  -n envoy-gateway-system --create-namespace -f "$ROOT/platform/envoy-gateway.yaml" >/dev/null

say "3. envoy ai gateway $AI_GATEWAY_VERSION (InferencePool support for envoy gateway)"
$h upgrade --install aieg-crd "$AI_GATEWAY_CRDS_CHART" --version "$AI_GATEWAY_VERSION" -n envoy-ai-gateway-system --create-namespace >/dev/null
$h upgrade --install aieg "$AI_GATEWAY_CHART" --version "$AI_GATEWAY_VERSION" -n envoy-ai-gateway-system --create-namespace --wait --timeout 5m >/dev/null
$k -n envoy-gateway-system rollout status deploy/envoy-gateway --timeout=5m >/dev/null

say "4. cert-manager $CERT_MANAGER_VERSION"
$h upgrade --install cert-manager "$CERT_MANAGER_CHART" --version "$CERT_MANAGER_VERSION" \
  -n cert-manager --create-namespace -f "$ROOT/platform/cert-manager.yaml" --wait --timeout 5m >/dev/null

say "5. keda $KEDA_VERSION"
helm repo add kedacore "$KEDA_REPO" --force-update >/dev/null
$h upgrade --install keda kedacore/keda --version "$KEDA_VERSION" -n keda --create-namespace \
  -f "$ROOT/platform/keda.yaml" --wait --timeout 5m >/dev/null

say "6. kube-prometheus-stack $KUBE_PROMETHEUS_STACK_VERSION"
$h upgrade --install kube-prometheus-stack "$KUBE_PROMETHEUS_STACK_CHART" --version "$KUBE_PROMETHEUS_STACK_VERSION" \
  -n monitoring -f "$ROOT/platform/kube-prometheus-stack.yaml" -f "$ROOT/environments/$env/platform/kube-prometheus-stack.yaml" \
  --wait --timeout 10m >/dev/null

if [ "$env" != kind ]; then
  say "7. nvidia device plugin $NVIDIA_DEVICE_PLUGIN_VERSION (gpu nodes only)"
  helm repo add nvdp "$NVIDIA_DEVICE_PLUGIN_REPO" --force-update >/dev/null
  $h upgrade --install nvdp nvdp/nvidia-device-plugin --version "$NVIDIA_DEVICE_PLUGIN_VERSION" \
    -n kube-system -f "$ROOT/platform/nvidia-device-plugin.yaml" >/dev/null
else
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

for c in "${CHARTS[@]}"; do
  read -r rel chart ns <<<"$c"
  say "8. $chart -> $ns"
  # shellcheck disable=SC2046
  $h upgrade --install "$rel" "$ROOT/charts/$chart" -n "$ns" $(values_args "$env" "$chart") --wait --timeout 15m >/dev/null
done
say "done. $( [ "$env" = kind ] && echo "test it: scripts/smoke-test.sh --context $ctx" )"
