ai-inference-platform: a self-hosted LLM serving platform on AKS, laid out the way a platform team runs it.

  ai-inference-platform            public   this repo: helm charts, argo cd app-of-apps, kind lab
  ai-inference-platform-terraform  public   the custom terraform modules (aks, node pools, key vault,
                                            model storage, ...), released by tag
  ai-inference-platform-infra      private  the dev and prod roots that call those modules by tag; its
                                            tfvars, outputs and the argo cd root app carry azure ids


THE REQUEST PATH (read the files in this order to follow one request)

  client app (OpenAI SDK, team key "sk-...")
    |  https://<edge host>/v1/chat/completions
    v
  1. azure load balancer       static public ip from terraform's shared layer, so dns survives cluster rebuilds
    v
  2. API GATEWAY  edge envoy    charts/api-gateway (edge.*)           environments/<env>/api-gateway.yaml
       tls (cert-manager), http->https, request size and time limits, flood guard per envoy pod,
       optional client ip allowlist. only /v1/chat/completions, /v1/completions, /v1/embeddings,
       /v1/models are routed; litellm's admin api and ui are never public.
    v
  3. LLM GATEWAY  litellm       charts/llm-gateway                     environments/<env>/llm-gateway.yaml
       checks the team key, its budget and rpm/tpm, maps the public model name to backends,
       retries/cooldown, writes tokens and cost per key to postgres (chargeback).
    |
    |  dev (one T4, one replica): straight to the vllm service, steps 4 and 5 are switched off.
    |  a picker with one pod has nothing to choose
    |
    |  prod (several replicas): http://inference.gateway.svc.cluster.local/<model>/v1/...
    v
  4. INFERENCE GATEWAY  internal envoy   charts/api-gateway (inference.*) + the route in charts/inference-pool
       clusterip only. the route's backend is an InferencePool, not a Service.
    v
  5. ENDPOINT PICKER  llm-d     charts/inference-pool
       envoy asks it which pod gets this request; it scores pods on queue length, KV cache use and
       prefix cache hits (same system prompt -> same pod).
    v
  6. MODEL SERVER  vllm         charts/vllm                            environments/<env>/vllm.yaml
       one model per release. pinned weights copied from blob storage at start (workload identity, no keys),
       engine flags per environment (context length, batch size, prefix caching, memory share).
    v
  7. GPU node                   AKS gpu pool (terraform), nvidia device plugin + dcgm exporter from platform/

  around it: keda scales vllm on requests waiting in its queue (prod); prometheus scrapes envoy, litellm,
  vllm and the gpu; grafana dashboards ship as code (charts/dashboards); optional langsmith traces from litellm.


WHAT RUNS WHERE  (gitops/apps/values-<env>.yaml, read by argo cd and by the scripts)

                 kind   dev     prod
  ai gateway      on     off     on      envoy ai gateway: InferencePool support for envoy gateway
  inference pool  on     off     on      internal envoy + llm-d picker
  cert-manager    on     on      on
  keda            on     off     on
  gpu             off    on      on      device plugin + dcgm exporter
  dashboards      on     on      on


GITOPS  (how changes reach a cluster)

  private repo: terraform apply, then scripts/infra-values.sh <env> writes gitops/<env>/root-app.yaml
  this repo:    scripts/bootstrap-gitops.sh <env> --context <ctx> --root <that file>
                installs argo cd (platform/argocd.yaml) and applies the root app once.
  from then on: argo cd renders gitops/apps into one Application per release and syncs them in waves
                (-3 crds, -2 add-ons, -1 dcgm and dashboards, 0 edge, 1 litellm and vllm, 2 inference pool).
                a hand edit in the cluster is put back; a change is a commit.
  secrets:      never in git. key vault -> csi driver -> pod (litellm master key, database url, langsmith key).
  break glass:  scripts/deploy.sh installs the same set from the same files if argo cd is down.


OBSERVABILITY

  metrics     prometheus (kube-prometheus-stack). no kube-proxy or control plane targets on aks.
  gpu         dcgm exporter: DCGM_FI_DEV_GPU_UTIL_RATIO, DCGM_FI_DEV_FB_USED_BYTES, DCGM_FI_DEV_BOARD_POWER_WATTS
  dashboards  "AI inference platform": traffic and errors, tokens and spend per team, latency (TTFT,
              inter-token, queue time), capacity and gpu, USD per 1M output tokens. "LLM gateway (LiteLLM)".
  traces      langsmith via litellm's success callback, off by default (langsmith.enabled). prompts and
              answers are switched off for callbacks (turn_off_message_logging); model, tokens, latency and
              cost are sent. check one trace before relying on it.
  logs        azure log analytics (terraform, private repo).


FOLDERS

  charts/vllm, charts/inference-pool, charts/llm-gateway, charts/api-gateway, charts/dashboards
      our charts. values.yaml in each = every parameter with what it does and why.
  environments/kind|dev|prod/
      what each environment changes, with the reason next to each value. platform/ = third-party overrides.
  platform/
      versions.env (every third-party chart and CRD, pinned), base values for envoy gateway (+ the ai gateway
      extension), cert-manager, keda, kube-prometheus-stack, nvidia device plugin, dcgm exporter, argo cd.
  gitops/apps/
      the app-of-apps chart. versions.yaml is generated from platform/versions.env (scripts/sync-versions.sh).
  scripts/
      render, validate, deploy, bootstrap-gitops, smoke-test, kind-up/down, sync-versions, infra-values (placeholders)


COMMANDS  (make help lists them)

  make validate                 versions in sync, lint and render every chart and the gitops apps for kind, dev, prod
  make render ENV=dev         final yaml to out/dev/, plus out/dev/gitops.yaml = the apps argo cd will create
  make kind-up && make deploy ENV=kind && make smoke      the whole path on a laptop, end-to-end test
  make smoke ENV=dev CTX=<aks context>                  the same checks against dev after argo cd synced

  a real environment (costs money, applied by hand from the private repo, never from here):
    terraform bootstrap -> <env>/shared (kept) -> dns A record for the edge name, once -> <env>/cluster (per sitting)
    -> infra-values.sh <env> -> upload the weights once -> scripts/bootstrap-gitops.sh here -> make smoke
    -> destroy <env>/cluster
  certificates: let's encrypt staging on dev (5 production certificates per name per week, and every
    rebuild asks again). switch environments/dev/api-gateway.yaml to production for the demo day.


WHAT IS SIMULATED ON KIND

  kind runs llm-d-inference-sim instead of vllm (no GPU): same OpenAI API, same vllm:* metrics, no model.
  numbers from kind are simulator numbers, never vLLM numbers. everything else on kind is the real
  component at the pinned version. the vllm flags, the weight copy, the GPU scheduling, key vault sync
  and azure postgres are rendered and validated, not run, until dev is applied.


VERSIONS  (platform/versions.env; app images in each chart's values.yaml)

  vllm v0.34.0, litellm v1.111.0, llm-d endpoint picker v1.0.0, InferencePool CRD v1.6.2,
  envoy gateway v1.10.0, envoy ai gateway v1.3.0, cert-manager v1.21.3, keda 2.21.1,
  kube-prometheus-stack 94.3.0, nvidia device plugin 0.20.2, dcgm exporter 4.10.0, argo cd chart 10.20.2
