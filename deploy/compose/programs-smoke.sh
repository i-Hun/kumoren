#!/bin/bash
# The OpenAI API and the agent of an editor (ADR-0117) against the personal
# agent, a real engine and a real approval. agent-smoke.sh calls it while the
# personal agent is served.
set -euo pipefail
cd "$(dirname "$0")"
. ./.env
export KUMONREN_URL=http://127.0.0.1:4000 KUMONREN_TOKEN
personal() { docker compose -f compose.yaml -f personal.yaml "$@"; }
id="$(date +%s)-$RANDOM"
fail() { echo "programs smoke: $*" >&2; exit 1; }
provider_admin() {
  personal exec -T provider \
    curl -fsS -m 15 -X "$1" "http://127.0.0.1:8080$2" \
    -H 'content-type: application/json' ${3:+-d "$3"}
}
. ../turns.sh
# A yes is needed only where the operator allows less than everything, and the
# tool `send` exists only with a receiver.
serve() { personal up --detach --no-deps --force-recreate --wait hub engine >/dev/null; }
restore() {
  provider_admin POST /__admin/mappings/reset "{}" >/dev/null
  unset KUMONREN_SEND_URL KUMONREN_AUTONOMY
  serve
}
export KUMONREN_SEND_URL=http://provider:8080/send KUMONREN_AUTONOMY=read
trap restore EXIT
serve
v1() { # PATH [CURL ARGUMENTS]
  curl -fsS -N -m 150 "$KUMONREN_URL/v1/$1" \
    -H "authorization: Bearer $KUMONREN_TOKEN" \
    -H 'content-type: application/json' "${@:2}"
}
sends() {
  provider_admin POST /__admin/requests/count \
    '{"method":"POST","urlPath":"/send"}' | jq -er .count
}

model="$(v1 models | jq -er '.data[0].id')"
stub hello ''
said="$(v1 chat/completions -d "$(jq -nc --arg model "$model" --arg text "hello-$id" \
  '{model:$model,stream:true,messages:[{role:"user",content:$text}]}')")"
[[ $(sed -n 's/^data: {/{/p' <<<"$said" |
  jq -rsj 'map(.choices[0].delta.content // "") | add') == "hello-$id" ]] ||
  fail "no streamed answer: $said"
grep -qx 'data: \[DONE\]' <<<"$said" || fail "the stream has no end: $said"
echo 'ok: a client of the OpenAI API got a streamed answer'

docker build --quiet -f ../app.Dockerfile --build-arg APP=cli \
  -t kumonren-cli ../.. >/dev/null || fail 'the client was not built'
stub editor '' send "{\"text\":\"editor-$id\"}"
stub editor "call-send-editor-$id"
before="$(sends)"
# The editor and its agent talk in lines of JSON.
coproc agent {
  docker run --rm -i --network host -e KUMONREN_URL -e KUMONREN_TOKEN \
    kumonren-cli acp
}
say() { printf '%s\n' "$1" >&"${agent[1]}"; }
# Sets `heard` to the next line that the filter takes. No subshell: it would
# not have the pipes of the agent.
await() { # JQ_FILTER
  local line
  heard=''
  while read -r -t 150 line <&"${agent[0]}"; do
    heard="$line"
    jq -e "$1" <<<"$line" >/dev/null && return
  done
  fail "the agent of the editor did not say: $1; the last line: $heard"
}
say '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":1}}'
await '.id == 0 and .result.protocolVersion == 1'
say '{"jsonrpc":"2.0","id":1,"method":"session/new","params":{"cwd":"/","mcpServers":[]}}'
await '.id == 1 and .result.sessionId != null'
say "$(jq -c --arg text "editor-$id" \
  '{jsonrpc:"2.0",id:2,method:"session/prompt",params:{sessionId:.result.sessionId,
    prompt:[{type:"text",text:$text}]}}' <<<"$heard")"
await '.method == "session/request_permission"'
[[ $(sends) == "$before" ]] || fail 'the call ran before the yes of the person'
say "$(jq -c '{jsonrpc:"2.0",id:.id,
  result:{outcome:{outcome:"selected",optionId:"allow_once"}}}' <<<"$heard")"
await '.id == 2 and .result.stopReason == "end_turn"'
[[ $(sends) == "$((before + 1))" ]] || fail 'the approved call did not run once'
eval "exec ${agent[1]}>&-"
echo 'ok: an editor ran a turn with an approval'
