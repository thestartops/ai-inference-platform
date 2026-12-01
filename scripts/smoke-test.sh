#!/usr/bin/env bash
# end-to-end check of the request path. every check prints PASS or FAIL with what it saw.
#   client -> edge gateway (https) -> litellm (team key) -> [inference gateway -> picker] -> engine pod
# the bracketed hops only where components.inferencePool is on (kind, prod; stage calls vllm directly)
#   scripts/smoke-test.sh --context kind-aip-kind
#   scripts/smoke-test.sh --context <aks context> --env stage [--host <edge host name>]
source "$(dirname "$0")/lib.sh"
ctx=""; env=kind; host=""
while [ $# -gt 0 ]; do
  case "$1" in
    --context) ctx="${2:?context}"; shift 2 ;;
    --env) env="${2:?env}"; shift 2 ;;
    --host) host="${2:?host}"; shift 2 ;;
    *) die "usage: scripts/smoke-test.sh --context <ctx> [--env kind|stage|prod] [--host name]" ;;
  esac
done
[ -n "$ctx" ] || die "pass --context explicitly"; need_env "$env"
k="kubectl --context $ctx"
# the edge name: --host, else the private repo's generated values (INFRA_VALUES_DIR), else the env file
infra_edge="$(infra_dir "$env")/api-gateway.yaml"
[ -n "$host" ] || host="$( [ "$env" = kind ] && echo llm.kind.local || yq -r '.edge.hostname' < "$( [ -f "$infra_edge" ] && echo "$infra_edge" || echo "$ROOT/environments/$env/api-gateway.yaml")")"
model=llama-3.1-8b-instruct
pass=0; failn=0
check() { if [ "$2" = "$3" ]; then echo "PASS $1 ($3)"; pass=$((pass+1)); else echo "FAIL $1: want $2, got $3"; failn=$((failn+1)); fi; }

pids=()
cleanup() { kill "${pids[@]}" 2>/dev/null || true; }
trap cleanup EXIT
$k -n gateway port-forward svc/edge 18443:443 18080:80 >/dev/null 2>&1 & pids+=($!)
$k -n llm-gateway port-forward svc/litellm 14000:4000 >/dev/null 2>&1 & pids+=($!)
sleep 4
edge() { curl -sk --resolve "$host:18443:127.0.0.1" "https://$host:18443$1" "${@:2}"; }

say "1. a team key from the llm gateway's admin api (inside the cluster only, master key)"
master="$($k -n llm-gateway get secret litellm-secrets -o jsonpath='{.data.master-key}' | base64 -d)"
key="$(curl -s localhost:14000/key/generate -H "Authorization: Bearer $master" -H 'content-type: application/json' \
  -d "{\"models\":[\"$model\"],\"team_id\":\"smoke\",\"max_budget\":1,\"rpm_limit\":60,\"duration\":\"1h\"}" | jq -r .key)"
check "team key issued" sk- "${key:0:3}"

say "2. chat completion through the whole path"
body="{\"model\":\"$model\",\"messages\":[{\"role\":\"user\",\"content\":\"say hello\"}],\"max_tokens\":20}"
resp="$(edge /v1/chat/completions -H "Authorization: Bearer $key" -H 'content-type: application/json' -d "$body" -w '\n%{http_code}')"
check "chat status" 200 "$(tail -1 <<<"$resp")"
check "answer from the model" "$model" "$(head -1 <<<"$resp" | jq -r .model)"

say "3. streaming"
stream="$(edge /v1/chat/completions -N -H "Authorization: Bearer $key" -H 'content-type: application/json' \
  -d "{\"model\":\"$model\",\"stream\":true,\"messages\":[{\"role\":\"user\",\"content\":\"count\"}],\"max_tokens\":10}")"
check "stream ends with [DONE]" "data: [DONE]" "$(grep -v '^$' <<<"$stream" | tail -1)"
check "stream has chunks" yes "$( [ "$(grep -c '^data: {' <<<"$stream")" -ge 3 ] && echo yes || echo no)"

say "4. what must be refused"
check "no key -> 401" 401 "$(edge /v1/chat/completions -o /dev/null -w '%{http_code}' -H 'content-type: application/json' -d "$body")"
check "admin api not public -> 404" 404 "$(edge /key/generate -o /dev/null -w '%{http_code}' -X POST)"
check "http -> https 301" 301 "$(curl -s --resolve "$host:18080:127.0.0.1" "http://$host:18080/v1/models" -o /dev/null -w '%{http_code}')"
blocked="$($k run np-probe-$$ --rm -i --restart=Never --image=curlimages/curl:8.23.0 -n default --command -- \
  curl -s -m 5 -o /dev/null -w '%{http_code}' http://vllm-llama-3-1-8b-instruct.models.svc:8000/v1/models 2>/dev/null || true)"
check "engine not reachable from another namespace" blocked "$( [[ "$blocked" =~ ^(000|)$ ]] || [[ "$blocked" == *"000"* ]] && echo blocked || echo "open:$blocked")"

if component_on "$env" inferencePool; then
say "5. the endpoint picker spreads requests over the engine pods"
for i in $(seq 1 12); do
  edge /v1/chat/completions -o /dev/null -H "Authorization: Bearer $key" -H 'content-type: application/json' \
    -d "{\"model\":\"$model\",\"messages\":[{\"role\":\"user\",\"content\":\"q$i $RANDOM\"}],\"max_tokens\":40}" &
done; wait
pods_seen="$($k -n models logs deploy/llama-3-1-8b-instruct-epp --since=2m | grep -oE '"(pod|endpoint|targetPod|address)":"[^"]+"' | sort -u | wc -l)"
echo "     picker log lines naming a target: $pods_seen distinct values"
served="$(for p in $($k -n models get pods -l inference.platform/model=llama-3-1-8b-instruct -o name); do
  $k -n models exec "$p" -- sh -c 'wget -qO- localhost:8000/metrics 2>/dev/null || curl -s localhost:8000/metrics' \
  | awk '/^vllm:request_success_total/ {s+=$NF} END {print (s>0)?1:0}'; done | paste -sd+ | bc)"
check "more than one engine pod served requests" yes "$( [ "${served:-0}" -ge 2 ] && echo yes || echo "no ($served)")"
else
  say "5. no picker in $env: the one engine pod answers"
  served="$(for p in $($k -n models get pods -l inference.platform/model=llama-3-1-8b-instruct -o name); do
    $k -n models exec "$p" -- sh -c 'wget -qO- localhost:8000/metrics 2>/dev/null || curl -s localhost:8000/metrics' \
    | awk '/^vllm:request_success_total/ {s+=$NF} END {print (s>0)?1:0}'; done | paste -sd+ | bc)"
  check "the engine pod served requests" yes "$( [ "${served:-0}" -ge 1 ] && echo yes || echo "no ($served)")"
fi

say "6. autoscaling and alerts are wired"
component_on "$env" keda && check "keda scaledobject ready" True "$($k -n models get scaledobject -o jsonpath='{.items[0].status.conditions[?(@.type=="Ready")].status}')"
$k -n monitoring port-forward svc/kube-prometheus-stack-prometheus 19090:9090 >/dev/null 2>&1 & pids+=($!); sleep 3
series="$(curl -s 'localhost:19090/api/v1/query' --data-urlencode 'query=count(vllm:num_requests_waiting{namespace="models"})' | jq -r '.data.result[0].value[1] // 0')"
want=1; component_on "$env" inferencePool && want=2
check "prometheus scrapes every engine pod" yes "$( [ "$series" -ge "$want" ] && echo yes || echo "no ($series)")"
rules="$(curl -s localhost:19090/api/v1/rules | jq '[.data.groups[].rules[].name | select(startswith("Vllm"))] | length')"
check "vllm alert rules loaded" 5 "$rules"

echo; echo "passed $pass, failed $failn"
[ "$failn" = 0 ]
