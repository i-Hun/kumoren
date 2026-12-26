# shellcheck shell=bash
# Web search on Kubernetes (webSearch.enabled): the real MCP server, SearXNG and
# Smokescreen. A search engine and a page are stand-ins in the pod of the model,
# so nothing leaves the cluster. kind/smoke.sh sources it in a subshell and
# defines `kube`, `tunnel` and `provider_admin`.
set -euo pipefail
id="$(date +%s)-$RANDOM"

fail() { echo "web search smoke: $*" >&2; exit 1; }
. ../turns.sh

web_search() { # true or false: installs it or removes it
  helm upgrade kumonren ../helm/kumonren --kube-context kind-kumonren --namespace kumonren \
    --reuse-values --wait --timeout 5m --set "webSearch.enabled=$1" \
    --set 'webSearch.engines={tineye}' >/dev/null
}
server() { kube exec -i deployment/kumonren-hub -c hub -- /app/entrypoint.sh run server "$@"; }
cleanup() {
  local status=$?
  provider_admin POST /__admin/mappings/reset "{}" >/dev/null || status=1
  server off local company web >/dev/null || status=1
  web_search false || status=1
  exit "$status"
}
# A cluster of an earlier run has no secret for SearXNG yet.
if [[ -z "$(kube get secret kumonren -o 'jsonpath={.data.SEARXNG_SECRET}')" ]]; then
  kube patch secret kumonren --type=merge \
    -p "{\"stringData\":{\"SEARXNG_SECRET\":\"$(od -An -N32 -tx1 /dev/urandom | tr -d ' \n')\"}}"
fi
web_search true
trap cleanup EXIT

# The only engine is one of ours: TinEye is kept and removed, so none of SearXNG's
# own is left. The proxy refuses private addresses, and the stand-in has one.
stand_in=http://provider:8080
address="$(kube get service provider -o 'jsonpath={.spec.clusterIP}')"
engine='
engines:
  - name: pages
    engine: json_engine
    shortcut: pages
    categories: general
    enable_http: true
    enable_http2: false
    search_url: '"$stand_in"'/web-search?q={query}
    results_query: results
    url_query: url
    title_query: title
    content_query: content
'
kube get configmap kumonren-searxng -o json |
  jq --arg engine "$engine" '.data["settings.yml"] += $engine' | kube replace -f - >/dev/null
kube get configmap kumonren-web-egress -o json |
  jq --arg address "$address" '.data["config.yaml"] += "allow_addresses: [" + $address + "]\n"' |
  kube replace -f - >/dev/null
kube patch networkpolicy kumonren-web-egress --type=json -p '[{"op":"add","path":"/spec/egress/-",
  "value":{"to":[{"podSelector":{"matchLabels":{"app":"provider"}}}],"ports":[{"protocol":"TCP","port":8080}]}}]' >/dev/null
for part in searxng web-egress; do
  kube rollout restart "deployment/kumonren-$part" >/dev/null
  kube rollout status "deployment/kumonren-$part" --timeout 180s >/dev/null
done

# Neither of the two that handle what strangers write reaches the hub, directly
# or through the proxy, which lets them reach the stand-in.
through() { # DEPLOYMENT PROXY URL: PROXY is empty for the direct way
  kube exec "deployment/$1" -- env "http_proxy=$2" wget -q -T 10 -O /dev/null "$3" 2>/dev/null
}
proxy=http://kumonren-web-egress:4750
through kumonren-web-search "$proxy" "$stand_in/__admin/health" || fail "the proxy lets nothing through"
! through kumonren-web-search "" http://kumonren-hub:4000/healthz || fail "web search reaches the hub"
! through kumonren-web-search "" "$stand_in/__admin/health" || fail "web search has a way past the proxy"
! through kumonren-web-search "$proxy" http://kumonren-hub:4000/healthz || fail "the proxy reaches the hub"
echo "ok: web search leaves only through the proxy, which refuses what is inside"

provider_admin POST /__admin/mappings "$(jq -nc --arg url "$stand_in/web-page-$id" '
  {request:{method:"GET",urlPath:"/web-search"}, response:{status:200,
   headers:{"content-type":"application/json"},
   jsonBody:{results:[{url:$url, title:"Found page", content:"What it says"}]}}}')" >/dev/null
provider_admin POST /__admin/mappings "$(jq -nc --arg id "$id" '
  {request:{method:"GET",urlPath:("/web-page-" + $id)}, response:{status:200,
   headers:{"content-type":"text/html"},
   body:("<html><body><h1>Found page</h1><p>proof-of-page-" + $id + "</p></body></html>")}}')" >/dev/null
# The model searches, reads what it found and answers.
step() { # PRIORITY SEEN CALL TOOL ARGUMENTS
  local message
  if [[ $3 ]]; then
    message="$(jq -nc --arg call "$3-$id-call" --arg arguments "$(jq -nc --arg tool "$4" \
      --argjson arguments "$5" '{tool:$tool, arguments:$arguments}')" '{role:"assistant",content:"",
      tool_calls:[{id:$call,type:"function",function:{name:"call_tool",arguments:$arguments}}]}')"
  else
    message="$(jq -nc --arg text "answer-$id" '{role:"assistant",content:$text}')"
  fi
  provider_admin POST /__admin/mappings "$(jq -nc --argjson priority "$1" --arg seen "$2" \
    --arg question "search-$id" --argjson message "$message" '
    {priority:$priority, request:{method:"POST",urlPath:"/v1/chat/completions",bodyPatterns:
      ([{contains:$question}] + (if $seen == "" then [] else [{contains:$seen}] end))},
     response:{status:200,headers:{"content-type":"application/json"},jsonBody:{
       model:"synthetic-model", usage:{prompt_tokens:100,completion_tokens:10},
       choices:[{message:$message}]}}}')" >/dev/null
}
step 3 "" search web/searxng_web_search '{"query":"what is new"}'
step 2 "search-$id-call" read web/web_url_read "{\"url\":\"$stand_in/web-page-$id\"}"
step 1 "read-$id-call" ""

kube get configmap kumonren-web-search -o 'jsonpath={.data.server\.json}' |
  server publish local company web /dev/stdin >/dev/null || fail "the server was not published"
server on local company web >/dev/null || fail "the server was not switched on"
for _ in $(seq 60); do
  kube exec deployment/kumonren-hub -c hub -- grep -q kumonren-web-search /gateway/config.json && break
  sleep 1
done
sleep 3
tunnel kumonren-hub 4001 4000 /healthz
ask web search
wait_turn "done" "$((SECONDS + 150))"
jq -e --arg text "answer-$id" '(.answer | fromjson) == {text:$text}' <<<"$turn" >/dev/null || fail "$turn"
read_back="$(provider_admin POST /__admin/requests/count "$(jq -nc --arg question "search-$id" \
  --arg proof "proof-of-page-$id" '{method:"POST", urlPath:"/v1/chat/completions",
  bodyPatterns:[{contains:$question},{contains:$proof}]}')" | jq -er .count)"
[[ $read_back -ge 1 ]] || fail "the model did not read the page"
echo "ok: the agent searched the web and read a page it found"
