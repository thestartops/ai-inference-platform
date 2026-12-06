# LiteLLM tenant setup on kind

Run the commands from `ai-inference-platform/`. The existing kind gateway uses one shared PostgreSQL database for team policies, virtual-key records and spend. Redis holds short-lived counters across the gateway's two replicas. Each tenant authenticates to LiteLLM with its own team's virtual keys. This provides application-level isolation within the shared gateway and database. Administrators can access all teams.

## Start the data services

For the existing demo cluster and gateway, run:

```bash
make kind-data CTX=kind-aip-kind
kubectl --context kind-aip-kind -n postgres-db get sts,svc,pvc,networkpolicy
kubectl --context kind-aip-kind -n redis-db get deploy,svc,networkpolicy
kubectl --context kind-aip-kind -n litellm-gateway rollout status deploy/litellm
```

The target installs the `postgres-db` and `redis-db` Helm releases in their respective namespaces from the sibling DB repository, waits for both workloads, runs a PostgreSQL query and checks Redis PING. It preserves the gateway release, including any Gemini overlay. PostgreSQL uses a PVC. Redis counters reset when its pod is replaced. Both Services are cluster-internal. The data-service NetworkPolicies permit ingress only from LiteLLM pods in the `litellm-gateway` namespace, on the service port. Keep workload creation and pod access in `litellm-gateway` restricted to platform operators.

For a **new** laptop cluster, run `make kind-up` followed by `make deploy ENV=kind`. The full install includes the same data setup, LiteLLM schema migrations, both gateway replicas and the local simulator.

## Create two tenant teams

Forward the admin interface to loopback and open `http://127.0.0.1:14000/ui`:

```bash
kubectl --context kind-aip-kind -n litellm-gateway port-forward --address 127.0.0.1 svc/litellm 14000:4000
```

1. Sign in as the kind proxy administrator. The chart uses the default username `admin` and the existing `master-key` in the `litellm-secrets` Secret for the password.
2. Under **Teams**, create the two lab teams below. If they already exist, review their settings before reusing them. Set the budget and RPM on each **team** so all its keys share the allowance.
3. Under **Virtual Keys**, issue the indicated number of inference keys, selecting the corresponding team and simulator model for each. Use a 24-hour expiry and leave per-key RPM unset for this check. Keep the keys in a private credential store. Each tenant's app receives only a key for its own team.

| Lab team | Allowed model | Team RPM | Team budget | Keys for verification |
|---|---|---:|---:|---:|
| tenant-a | llama-3.1-8b-instruct | 1 | USD 1 | 2 |
| tenant-b | llama-3.1-8b-instruct | 10 | USD 1 | 1 |

For the Streamlit client, set `LLM_API_KEY` to the selected team's key and `MODEL_NAME=llama-3.1-8b-instruct` in its private environment. Give each tenant its own app credential. A single Streamlit instance configured with one key attributes every session on that instance to the same team.

## Verify shared and independent limits

Use dedicated lab keys and leave the two teams idle for at least a minute before each run. Enter the three keys in the indicated order. The script targets Ready pods individually and calls only the local simulator.

```bash
scripts/check-kind-tenants.sh --context kind-aip-kind
```

| Request | Expected result |
|---|---|
| Tenant A, first key, replica 1 | HTTP 200 |
| Tenant A, second key, replica 2 | HTTP 429 because the first request used the team's allowance |
| Tenant B, own key, replica 2 | HTTP 200 while tenant A is limited |

Check LiteLLM's usage view for attribution to the two teams after spend logs flush. The simulator can report zero cost. The HTTP checks exercise the team request limit and its independence across tenants.

[LiteLLM teams and virtual keys](https://docs.litellm.ai/docs/proxy/multi_tenant_architecture) · [LiteLLM team rate limits](https://docs.litellm.ai/docs/proxy/rate_limits)
