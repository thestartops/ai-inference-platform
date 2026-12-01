#!/usr/bin/env bash
# placeholder helm values for the azure-derived settings, so stage and prod render without terraform:
# out/<env>/infra/<chart>.yaml. the real values come from the private infra repo (its
# scripts/infra-values.sh reads terraform outputs into generated/<env>/); point INFRA_VALUES_DIR there.
#   scripts/infra-values.sh stage --example
source "$(dirname "$0")/lib.sh"
env="${1:-}"; need_env "$env"
[ "$env" = kind ] && { echo "kind has no terraform; nothing to do"; exit 0; }
[ "${2:-}" = --example ] || die "this repo only writes placeholders (--example). real values: the infra repo's scripts/infra-values.sh"
dir="$ROOT/out/$env/infra"; mkdir -p "$dir"
o() { echo "from-terraform-$1"; }
{
  echo "# placeholders from scripts/infra-values.sh $env --example - render only"
  echo "serviceAccount: {workloadIdentityClientId: \"$(o vllm_client_id)\"}"
  echo "model: {azureBlob: {account: \"$(o model_storage_account)\", container: \"$(o model_container)\"}}"
  [ "$env" = prod ] && echo "image: {repository: \"$(o acr_login_server)/vllm/vllm-openai\"}"
} > "$dir/vllm.yaml"
{
  echo "# placeholders from scripts/infra-values.sh $env --example - render only"
  echo "serviceAccount: {workloadIdentityClientId: \"$(o litellm_client_id)\"}"
  echo "azureKeyVault: {name: \"$(o key_vault_name)\", tenantId: \"$(o tenant_id)\"}"
  if [ "$env" = prod ]; then echo "redis: {host: \"$(o redis_hostname)\"}"; fi
} > "$dir/llm-gateway.yaml"
echo "wrote $dir/vllm.yaml $dir/llm-gateway.yaml (placeholders)"
