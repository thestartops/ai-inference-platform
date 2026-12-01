ai-inference-platform: a self-hosted LLM serving platform on AKS, laid out the way a production team runs it.
Terraform builds Azure; Helm charts deploy the request path; one script deploys it all to kind, stage or prod.


THE REQUEST PATH (read the files in this order to follow one request)

  client app (OpenAI SDK, team key "sk-...")
    |  https://llm.example.com/v1/chat/completions
    v
  1. azure load balancer       public ip of the edge envoy service (terraform: aks, network)
    v
  2. API GATEWAY  edge envoy    charts/api-gateway  (edge.*)          environments/<env>/api-gateway.yaml
       tls (cert-manager), http->https, request size and time limits, flood guard per envoy pod,
       optional client ip allowlist. only /v1/chat/completions, /v1/completions, /v1/embeddings,
       /v1/models are routed; the admin api is never public.
    v
  3. LLM GATEWAY  litellm       charts/llm-gateway                     environments/<env>/llm-gateway.yaml
       checks the team key, its budget and rpm/tpm (counters in redis), maps the public model name to
       backends, retries/cooldown, writes tokens and cost per key to postgres (chargeback).
    |  http://inference.gateway.svc.cluster.local/<model>/v1/...
    v
  4. INFERENCE GATEWAY  internal envoy   charts/api-gateway (inference.*)   + the model's route in charts/inference-pool
       clusterip only. the route's backend is an InferencePool, not a Service.
    v
  5. ENDPOINT PICKER  llm-d     charts/inference-pool                  environments/<env>/inference-pool.yaml
       envoy asks it which pod gets this request; it scores each pod on queue length, KV cache use and
       prefix cache hits (same system prompt -> same pod).
    v
  6. MODEL SERVER  vllm         charts/vllm                            environments/<env>/vllm.yaml
       one model per release. weights copied from blob storage at start (workload identity), engine
       flags (batch size, context length, prefix caching, memory share) per environment.
    v
  7. GPU node                   terraform: node-pool (T4 spot in stage, A100 in prod), nvidia device plugin

  around it: keda scales vllm on requests waiting in its queue (not cpu); prometheus scrapes vllm,
  litellm and the picker; alerts in charts/vllm/templates/prometheusrule.yaml.


FOLDERS

  charts/vllm, charts/inference-pool, charts/llm-gateway, charts/api-gateway
      our four charts. values.yaml in each = every parameter with what it does and why.
  environments/kind|stage|prod/
      what each environment changes, with the reason next to each value. platform/ = third-party overrides.
  platform/
      versions.env (every third-party chart and CRD, pinned), base values for envoy gateway, envoy ai gateway,
      cert-manager, keda, kube-prometheus-stack, nvidia device plugin. crds/ = vendored CRD files.
  terraform/modules/
      network, aks, node-pool, acr, key-vault, model-storage, postgres, redis, workload-identity,
      observability, budget
  terraform/environments/stage|prod/
      the same main.tf in both; <env>.tfvars is the only difference. backend.tf = azure storage state.
  terraform/bootstrap/
      the state storage account (made once, before the environments)
  scripts/
      render, validate, deploy, kind-up/down, smoke-test, tf-plan, infra-values, upload-weights, mirror-images


COMMANDS  (make help lists them)

  make render ENV=prod      writes the final kubernetes yaml to out/prod/. this is "what prod runs", value by value
  make validate             lint + render every chart for kind, stage, prod
  make kind-up && make deploy ENV=kind && make smoke      the whole path on a laptop, end-to-end test
  make validate-server      stage/prod manifests checked by a real API server (kind) without creating them
  make tf-check             terraform fmt, validate, tflint (no azure login)
  make plan ENV=stage       terraform plan, local state in out/, never applies (needs az login)

  to stand up a real environment later (costs money, not done here):
    terraform/bootstrap apply -> environments/<env> init with backend config + apply
    -> scripts/infra-values.sh <env> -> scripts/upload-weights.sh -> (prod) scripts/mirror-images.sh
    -> scripts/deploy.sh <env> --context <aks context>


WHAT IS SIMULATED ON KIND

  kind runs llm-d-inference-sim instead of vllm (no GPU): same OpenAI API, same vllm:* metrics, no model.
  everything else on kind is the real component at the pinned version. the vllm flags, the weight copy,
  the GPU scheduling, azure key vault sync and azure redis/postgres are rendered and server-validated,
  not run, until stage is applied.


VERSIONS  (platform/versions.env; app images in each chart's values.yaml)

  vllm v0.34.0, litellm v1.111.0, llm-d endpoint picker v1.0.0, InferencePool CRD v1.6.2,
  envoy gateway v1.10.0, envoy ai gateway v1.3.0, cert-manager v1.21.3, keda 2.21.1,
  kube-prometheus-stack 94.3.0, nvidia device plugin 0.20.2, azurerm 5.15.0, kubernetes 1.37 (kind)
