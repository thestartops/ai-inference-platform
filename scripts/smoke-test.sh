#!/usr/bin/env bash
# end-to-end check of the request path. every check prints PASS or FAIL with what it saw.
#   client -> edge gateway (https) -> litellm (team key) -> [inference gateway -> picker] -> engine pod
# the bracketed hops only where components.inferencePool is on (kind, prod; dev calls vllm directly)
#   scripts/smoke-test.sh --context kind-aip-kind
#   scripts/smoke-test.sh --context <aks context> --env dev --host <edge host name> [--public]
# --public adds the same checks from outside: real dns, real certificate (production let's encrypt).
# it calls the edge through a port-forward, so it proves the cluster path, not the public ip. from
# outside, also run: curl -sv https://<edge host>/v1/models  (expect 401: no key)
source "$(dirname "$0")/lib.sh"
ctx=""; env=kind; host=""; public=0
while [ $# -gt 0 ]; do
  case "$1" in
    --context) ctx="${2:?context}"; shift 2 ;;
    --env) env="${2:?env}"; shift 2 ;;
    --host) host="${2:?host}"; shift 2 ;;
    --public) public=1; shift ;;
    *) die "usage: scripts/smoke-test.sh --context <ctx> [--env kind|dev|prod] [--host name] [--public]" ;;
  esac
done
need_env "$env"; need_cluster_ctx "$env" "$ctx"
select_namespaces "$env"
[ "$public" = 1 ] && [ "$env" = kind ] && die "--public needs a real dns name and certificate: dev or prod only"
k="kubectl --context $ctx"
# the edge name: --host, else the private repo's generated values (INFRA_VALUES_DIR=<infra repo>/generated/<env>).
# never the env file: it holds a placeholder (llm-dev.example.com), and envoy's https listener only
# answers for the real name, so every check would fail on tls, or the script would stop at step 2
infra_edge="$(infra_dir "$env")/api-gateway.yaml"
if [ -z "$host" ]; then
  if [ "$env" = kind ]; then host=llm.kind.local
  elif [ -f "$infra_edge" ]; then host="$(yq -r '.edge.hostname' < "$infra_edge")"
  else die "no edge host for $env: pass --host <name> (make smoke HOST=...) or INFRA_VALUES_DIR=<infra repo>/generated/$env"
  fi
fi
case "$host" in ""|null|*example.com|from-terraform-*) die "edge host '$host' is a placeholder: pass --host <the real name>" ;; esac
model=llama-3.1-8b-instruct
pass=0; failn=0
check() { if [ "$2" = "$3" ]; then echo "PASS $1 ($3)"; pass=$((pass+1)); else echo "FAIL $1: want $2, got $3"; failn=$((failn+1)); fi; }

pids=()
codes=""
cleanup() { kill "${pids[@]}" 2>/dev/null || true; [ -n "$codes" ] && rm -rf "$codes"; }
trap cleanup EXIT
# wait for a port-forward instead of a fixed sleep, and say which one never came up
wait_port() {
  for _ in $(seq 1 30); do (echo >"/dev/tcp/127.0.0.1/$1") 2>/dev/null && return 0; sleep 1; done
  die "port-forward to $2 did not come up on localhost:$1"
}
$k -n "$EDGE_NAMESPACE" port-forward svc/edge 18443:443 18080:80 >/dev/null 2>&1 & pids+=($!)
$k -n "$LITELLM_NAMESPACE" port-forward svc/litellm 14000:4000 >/dev/null 2>&1 & pids+=($!)
wait_port 18443 svc/edge; wait_port 14000 svc/litellm
# curl exits non-zero on a tls or connection error. under set -e that ended the whole run inside a
# $(...) assignment with no summary, so the assignments below end in || true and the checks say FAIL
edge() { curl -sk --resolve "$host:18443:127.0.0.1" "https://$host:18443$1" "${@:2}"; }

say "1. a team key from the llm gateway's admin api (inside the cluster only, master key)"
master="$($k -n "$LITELLM_NAMESPACE" get secret litellm-secrets -o jsonpath='{.data.master-key}' | base64 -d)" \
  || die "can't read the litellm master key (secret litellm-secrets in $LITELLM_NAMESPACE)"
# litellm 1.111 refuses a key whose team is not in the database ("Team doesn't exist in db"), so make
# the team first. a second run gets "already exists", which is fine
curl -s localhost:14000/team/new -H "Authorization: Bearer $master" -H 'content-type: application/json' \
  -d '{"team_id":"smoke","team_alias":"smoke"}' >/dev/null || true
key="$(curl -s localhost:14000/key/generate -H "Authorization: Bearer $master" -H 'content-type: application/json' \
  -d "{\"models\":[\"$model\"],\"team_id\":\"smoke\",\"max_budget\":1,\"rpm_limit\":60,\"duration\":\"1h\"}" | jq -r .key)" || true
check "team key issued" sk- "${key:0:3}"

say "2. chat completion through the whole path"
body="{\"model\":\"$model\",\"messages\":[{\"role\":\"user\",\"content\":\"say hello\"}],\"max_tokens\":20}"
resp="$(edge /v1/chat/completions -H "Authorization: Bearer $key" -H 'content-type: application/json' -d "$body" -w '\n%{http_code}')" || true
check "chat status" 200 "$(tail -1 <<<"$resp")"
check "answer from the model" "$model" "$(head -1 <<<"$resp" | jq -r .model 2>/dev/null)"

say "3. streaming"
stream="$(edge /v1/chat/completions -N -H "Authorization: Bearer $key" -H 'content-type: application/json' \
  -d "{\"model\":\"$model\",\"stream\":true,\"messages\":[{\"role\":\"user\",\"content\":\"count\"}],\"max_tokens\":10}")" || true
# SSE allows CRLF; a short valid answer can arrive in a single content chunk.
stream=${stream//$'\r'/}
check "stream ends with [DONE]" "data: [DONE]" "$(grep -v '^$' <<<"$stream" | tail -1)"
check "stream contains generated text" true "$(
  sed -n 's/^data: *{/{/p' <<<"$stream" | jq -s 'any(.[] | .choices[]?; (.delta.content? | type == "string" and length > 0))'
)"

say "4. what must be refused"
check "no key -> 401" 401 "$(edge /v1/chat/completions -o /dev/null -w '%{http_code}' -H 'content-type: application/json' -d "$body")"
check "admin api not public -> 404" 404 "$(edge /key/generate -o /dev/null -w '%{http_code}' -X POST)"
check "http -> https 301" 301 "$(curl -s --resolve "$host:18080:127.0.0.1" "http://$host:18080/v1/models" -o /dev/null -w '%{http_code}')"
# the engine must refuse pods from other namespaces. curl's exit code tells a real block (28 timeout,
# 7 refused) from a probe that never ran (no output), which used to count as blocked. the same probe
# from the allowed namespace (below) must get through, so a broken probe can't pass
# kubectl run -i sometimes attaches after a fast pod has exited and prints nothing (1 run in 3 on kind,
# 2026-12-02), so an empty answer is tried once more. a real block still prints 000 rc=28 or rc=7
probe() {
  local out="" i
  for i in 1 2; do
    out="$( { $k run "np-probe-$1-$$-$i" --rm -i --quiet --restart=Never --image=curlimages/curl:8.23.0 -n "$1" --command -- \
        sh -c 'curl -s -m 5 -o /dev/null -w "%{http_code}" "$1"; echo " rc=$?"' sh "http://vllm-llama-3-1-8b-instruct.$MODEL_NAMESPACE.svc:8000/v1/models" \
        2>/dev/null | grep -oE '[0-9]{3} rc=[0-9]+' | tail -1; } || true)"
    [ -n "$out" ] && break
  done
  echo "$out"
}
# who may call the engine: litellm's namespace when it calls vllm directly, the internal envoy's
# namespace when the inference pool sits in between
ctl_ns="$LITELLM_NAMESPACE"; component_on "$env" inferencePool && ctl_ns="$EDGE_NAMESPACE"
allowed="$(probe "$ctl_ns")"
check "control: $ctl_ns reaches the engine" "200 rc=0" "${allowed:-probe did not run}"
blocked="$(probe default)"
check "engine not reachable from another namespace" blocked \
  "$(case "$blocked" in "000 rc=28"|"000 rc=7") echo blocked ;; "") echo "probe did not run" ;; *) echo "open: $blocked" ;; esac)"

# successful requests each engine pod has served so far, one "pod count" line per pod
# read through a port-forward to each pod: the simulator image has no shell, so kubectl exec can't
# run there, and a port-forward enters the pod directly (the network policy doesn't apply to it)
engine_counts() {
  local p pf port=18300
  for p in $($k -n "$MODEL_NAMESPACE" get pods -l inference.platform/model=llama-3-1-8b-instruct -o name); do
    $k -n "$MODEL_NAMESPACE" port-forward "$p" "$port:8000" >/dev/null 2>&1 & pf=$!
    for _ in $(seq 1 40); do (echo >"/dev/tcp/127.0.0.1/$port") 2>/dev/null && break; sleep 0.25; done
    echo "$p $(curl -s "localhost:$port/metrics" | awk '/^vllm:request_success_total/ {s+=$NF} END {print s+0}')"
    kill "$pf" 2>/dev/null || true; wait "$pf" 2>/dev/null || true
    port=$((port+1))
  done
}
# pods whose count went up between two engine_counts snapshots
pods_that_served() { awk 'NR==FNR {b[$1]=$2; next} ($2+0) > (b[$1]+0) {n++} END {print n+0}' <(echo "$1") <(echo "$2"); }

if component_on "$env" inferencePool; then
say "5. the endpoint picker spreads requests over the engine pods"
before="$(engine_counts)" || true
codes="$(mktemp -d)"; req_pids=()
for i in $(seq 1 12); do
  edge /v1/chat/completions -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer $key" -H 'content-type: application/json' \
    -d "{\"model\":\"$model\",\"messages\":[{\"role\":\"user\",\"content\":\"q$i $RANDOM\"}],\"max_tokens\":40}" >"$codes/$i" &
  req_pids+=($!)
done
# only the requests: a bare wait would also wait for the port-forwards, which never exit
wait "${req_pids[@]}" || true
check "burst of 12 answered 200" 12 "$(cat "$codes"/* | grep -c '^200$')"
after="$(engine_counts)" || true
check "more than one engine pod served this burst" yes \
  "$(n="$(pods_that_served "$before" "$after")"; [ "$n" -ge 2 ] && echo yes || echo "no ($n)")"
pods_seen="$($k -n "$MODEL_NAMESPACE" logs deploy/llama-3-1-8b-instruct-epp --since=2m | grep -oE '"(pod|endpoint|targetPod|address)":"[^"]+"' | sort -u | wc -l)" || true
echo "     picker log lines naming a target: $pods_seen distinct values"
else
  say "5. no picker in $env: the one engine pod answers"
  check "the engine pod served requests" yes \
    "$(n="$(pods_that_served "$(engine_counts | awk '{print $1, 0}')" "$(engine_counts)")"; [ "$n" -ge 1 ] && echo yes || echo "no ($n)")"
fi

say "6. autoscaling and alerts are wired"
component_on "$env" keda && check "keda scaledobject ready" True "$($k -n "$MODEL_NAMESPACE" get scaledobject -o jsonpath='{.items[0].status.conditions[?(@.type=="Ready")].status}')"
$k -n monitoring port-forward svc/kube-prometheus-stack-prometheus 19090:9090 >/dev/null 2>&1 & pids+=($!)
wait_port 19090 svc/kube-prometheus-stack-prometheus
want=1; component_on "$env" inferencePool && want=2
# a pod that just started is scraped on the next interval: ask for up to a minute
for _ in $(seq 1 12); do
  series="$(curl -s 'localhost:19090/api/v1/query' --data-urlencode "query=count(vllm:num_requests_waiting{namespace=\"$MODEL_NAMESPACE\"})" | jq -r '.data.result[0].value[1] // 0')" || true
  [ "${series:-0}" -ge "$want" ] && break; sleep 5
done
check "prometheus scrapes every engine pod" yes "$( [ "${series:-0}" -ge "$want" ] && echo yes || echo "no ($series)")"
rules="$(curl -s localhost:19090/api/v1/rules | jq '[.data.groups[].rules[].name | select(startswith("Vllm"))] | length')" || true
check "vllm alert rules loaded" 5 "$rules"

if [ "$public" = 1 ]; then
say "7. from outside the cluster: the real dns name and certificate, normal tls verification"
# what a client sees. no --resolve, no -k: a staging or broken certificate fails here (curl 60 -> 000)
check "public: no key -> 401" 401 "$(curl -s -o /dev/null -w '%{http_code}' "https://$host/v1/models")"
pstream="$(curl -sN "https://$host/v1/chat/completions" -H "Authorization: Bearer $key" -H 'content-type: application/json' \
  -d "{\"model\":\"$model\",\"stream\":true,\"messages\":[{\"role\":\"user\",\"content\":\"count\"}],\"max_tokens\":10}")" || true
pstream=${pstream//$'\r'/}
check "public: stream ends with [DONE]" "data: [DONE]" "$(grep -v '^$' <<<"$pstream" | tail -1)"
fi

echo; echo "passed $pass, failed $failn"
[ "$failn" = 0 ]
