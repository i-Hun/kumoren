#!/bin/bash
# The check of deploy/smoke.sh against the hub in kind, then the checks of
# deploy/sandbox-smoke.sh for the Kubernetes driver. Needs jq.
set -euo pipefail
cd "$(dirname "$0")"
kubectl_cmd=(kubectl --context kind-kumonren --namespace kumonren)
kube() { "${kubectl_cmd[@]}" "$@"; }
secret() { kube get secret kumonren -o "go-template={{.data.$1 | base64decode}}"; }
# In a file, because a subshell opens tunnels too.
tunnels="$(mktemp)"
leave() {
  kube delete pod smoke-control --ignore-not-found --wait=false >/dev/null || true
  xargs -r kill <"$tunnels" 2>/dev/null || true
  rm -f "$tunnels"
}
trap leave EXIT
# Right after an upgrade a tunnel may lead to the old pod, so try a new one.
tunnel() { # SERVICE LOCAL_PORT PORT PATH
  local opened
  for _ in {1..10}; do
    "${kubectl_cmd[@]}" port-forward "service/$1" "$2:$3" >/dev/null 2>&1 &
    opened=$!
    echo "$opened" >>"$tunnels"
    sleep 2
    if curl -fsS -m 10 -o /dev/null "http://127.0.0.1:$2$4"; then return; fi
    kill "$opened" 2>/dev/null || true
  done
  echo "$1 does not answer" >&2
  exit 1
}

../admission/check.sh kind-kumonren kumonren kumonren
tunnel kumonren-hub 4001 4000 /healthz
KUMONREN_TOKEN="$(secret KUMONREN_TOKEN)"
KUMONREN_URL=http://127.0.0.1:4001
( export KUMONREN_TOKEN KUMONREN_URL; ../smoke.sh )

tunnel kumonren-launcher 4101 4100 /readyz
LAUNCHER_URL=http://127.0.0.1:4101
LAUNCHER_TOKEN="$(secret LAUNCHER_TOKEN)"
hub="http://$(kube get service kumonren-hub -o 'jsonpath={.spec.clusterIP}'):4000/healthz"
named="http://kumonren-hub.kumonren.svc.cluster.local:4000/healthz"
cluster="https://$(kube get service kubernetes --namespace default -o 'jsonpath={.spec.clusterIP}')/version"
node="https://$(kube get nodes -o 'jsonpath={.items[0].status.addresses[?(@.type=="InternalIP")].address}'):10250/healthz"
FORBIDDEN="$hub $named $cluster $node http://169.254.169.254/ https://1.1.1.1/ https://example.com/"
# The two in /dev are memory of the pod, not files of the node.
WRITABLE="/dev/mqueue /dev/shm /sandbox /tmp"
INSIDE=kubernetes.default.svc.cluster.local
INSIDE_DENIED='Deny: Private Range.*kubernetes\.default'
# Changes a value of the launcher. When that replaces its pod, waits for the old
# one to go and opens the tunnel again.
set_launcher_value() { # HELM OPTION...
  local old generation
  old="$(kube get pods -l app.kubernetes.io/component=launcher -o name)"
  generation="$(kube get deployment kumonren-launcher -o 'jsonpath={.metadata.generation}')"
  helm upgrade kumonren ../helm/kumonren --kube-context kind-kumonren --namespace kumonren \
    --reuse-values --wait --timeout 2m "$@" >/dev/null
  [ "$generation" != "$(kube get deployment kumonren-launcher -o 'jsonpath={.metadata.generation}')" ] ||
    return 0
  kube wait --for=delete "$old" --timeout 60s >/dev/null 2>&1 ||
    [ -z "$(kube get "$old" --ignore-not-found -o name)" ]
  tunnel kumonren-launcher 4101 4100 /readyz
}
allow() {
  set_launcher_value --set-json "launcher.hosts=$(jq -nc --arg hosts "$1" '$hosts | split(",")')"
}
# The proxy of the launcher refuses a host, the one behind it a private address.
denials() {
  kube logs deployment/kumonren-launcher --tail=-1
  kube logs deployment/kumonren-egress --tail=-1
}

# A closed way proves nothing if nobody can go it. So a pod like a sandbox, but
# without its label, must reach the addresses inside the cluster first.
image="$(kube get deployment kumonren-launcher \
  -o 'jsonpath={.spec.template.spec.containers[0].env[?(@.name=="SANDBOX_IMAGE")].value}')"
kube delete pod smoke-control --ignore-not-found >/dev/null
kube apply -f - >/dev/null <<END
apiVersion: v1
kind: Pod
metadata:
  name: smoke-control
spec:
  restartPolicy: Never
  terminationGracePeriodSeconds: 1
  automountServiceAccountToken: false
  securityContext:
    runAsNonRoot: true
    runAsUser: 10001
    seccompProfile: {type: RuntimeDefault}
  containers:
    - name: control
      image: $image
      command: [sleep, infinity]
      securityContext:
        allowPrivilegeEscalation: false
        capabilities: {drop: [ALL]}
END
kube wait --for=condition=Ready pod/smoke-control --timeout 60s >/dev/null
for address in "$hub" "$named" "$cluster" "$node" "https://$INSIDE/version"; do
  kube exec smoke-control -- curl -ksS -m 10 -o /dev/null "$address" ||
    { echo "a pod that is no sandbox cannot reach $address" >&2; exit 1; }
  echo "ok: another pod reaches $address"
done
kube delete pod smoke-control >/dev/null

crash() {
  # The connection may end together with the process.
  kube exec "sandbox-$1" -- bash -c 'kill -TERM 1' >/dev/null 2>&1 || true
  kube wait --for=jsonpath='{.status.phase}'=Succeeded "pod/sandbox-$1" --timeout 30s >/dev/null
}
holders() {
  kube get pods -o json | jq -r --arg claim "sandbox-$1" '.items[]
    | select(any(.spec.volumes[]?; .persistentVolumeClaim.claimName == $claim))
    | .metadata.labels["kumonren.dev/sandbox"]'
}
may() { # WANTED VERB RESOURCE [OPTION...]: the rights of the launcher
  local wanted="$1" answer
  shift
  # The status is an error when the answer is no.
  answer="$(kube auth can-i "$@" --as=system:serviceaccount:kumonren:kumonren-launcher 2>/dev/null || true)"
  expect "may the launcher $*" "$wanted" "${answer%% *}"
}
extra() {
  expect "the root is mounted read-only" ro "$(out "awk '\$2 == \"/\" {split(\$4, o, \",\"); print o[1]}' /proc/mounts")"
  refused "no token of Kubernetes" 'test -e /var/run/secrets/kubernetes.io/serviceaccount'
  may yes create pods
  may no get secrets
  may yes list pods
  may no watch pods
  may no list persistentvolumeclaims
  may no list secrets
  may no create deployments
  may no get pods --namespace default
}
(
  leave() { :; }
  . ../sandbox-smoke.sh
  # A removal that meets a start may delete the claim under a new pod.
  expect "a file" yes "$(out 'echo lost > ~/file && echo yes')"
  kube delete pvc "sandbox-$one" --wait=false >/dev/null
  expect "a disk that goes away under its pod" '{"state":"broken"} 200' "$(api GET "$one")"
  expect "start with a new disk" ' 204' "$(start "$one")"
  expect "the new disk is empty" '' "$(out 'cat ~/file 2>/dev/null')"
  allow "$outside"
  expect "the proxy lets it out" 200 "$(out "curl -sS -m 20 -o /dev/null -w '%{http_code}' https://$outside/")"
  kube scale deployment/kumonren-egress --replicas=0 >/dev/null
  kube wait --for=delete pod -l app.kubernetes.io/component=egress --timeout 60s >/dev/null
  refused "no way out without the proxy" "curl -ksS -m 4 https://$outside/"
  expect "commands do not need the proxy" fine "$(out 'echo fine')"
  allow ""
  expect "remove the disk" ' 204' "$(api DELETE "$one")"
  claim() { kube get pvc "sandbox-$one" --ignore-not-found -o name; }
  for _ in {1..30}; do [ -z "$(claim)" ] && break; sleep 1; done
  expect "no claim is left" '' "$(claim)"
  # What a launcher leaves that dies in the middle of a first start.
  kube create -f - >/dev/null <<END
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: sandbox-$one
spec:
  accessModes: [ReadWriteOnce]
  resources: {requests: {storage: 2Gi}}
END
  expect "a disk without a pod" '{"state":"stopped"} 200' "$(api GET "$one")"
  expect "start with the disk that is there" ' 204' "$(start "$one")"
)

provider_admin() {
  kube exec deployment/provider -- curl -fsS -m 15 -X "$1" "http://127.0.0.1:8080$2" \
    -H 'content-type: application/json' ${3:+-d "$3"}
}
kill_engine() {
  kube delete pod --grace-period=0 --force \
    -l app.kubernetes.io/instance=kumonren,app.kubernetes.io/component=engine
}
idle() { # [SECONDS]: starts a new launcher with this limit or the default one
  set_launcher_value --set "launcher.sandbox.idleSeconds=${1:-1800}"
}
hub_operator() { kube exec deployment/kumonren-hub -- /app/entrypoint.sh run "$@"; }
revive_engine() { kube rollout status deployment/kumonren-engine --timeout 60s; }
# `kind load` keeps no digest under a name, so give each image one on the node.
# It runs inside `$(...)`, where `set -e` is off, so each step returns its error.
pinned() { # NAME
  local tag="docker.io/library/kumonren-choice-$1:smoke" nodes node digest=
  printf 'FROM %s\nUSER root\nRUN echo made-of-%s > /etc/kumonren-image\nUSER 10001:10001\n' "$image" "$1" |
    docker build --quiet --tag "$tag" - >/dev/null || return 1
  kind load docker-image --name kumonren "$tag" >/dev/null 2>&1 || return 1
  nodes="$(kind get nodes --name kumonren)" || return 1
  for node in $nodes; do
    digest=$(docker exec "$node" ctr -n k8s.io images ls "name==$tag" | awk 'NR == 2 {print $3}') || return 1
    [[ -n "$digest" ]] || return 1
    docker exec "$node" ctr -n k8s.io images tag --force "$tag" "${tag%:*}@$digest" >/dev/null || return 1
  done
  [[ -n "$digest" ]] || return 1
  echo "${tag%:*}@$digest"
}
offer() { # IMAGES SIZES, as the launcher reads them
  local images sizes values version old
  images=$(jq -nc --arg list "$1" '$list | if . == "" then null else
    split(",") | map(split("=") | {key:.[0], value:.[1]}) | from_entries end')
  sizes=$(jq -nc --arg list "$2" '$list | if . == "" then null else
    split(",") | map(split("=") | (.[1] | split(":") | map(tonumber)) as $l |
      {key:.[0], value:{cpus:$l[0], memoryMb:$l[1]}}) | from_entries end')
  version=$(kube version -o json | jq -r .serverVersion.gitVersion)
  values="$(helm get values kumonren --kube-context kind-kumonren --namespace kumonren -o json |
    jq --argjson i "$images" --argjson s "$sizes" '.launcher.sandbox.images = $i | .launcher.sandbox.sizes = $s')"
  # The admin policy first: the launcher may make only the pods that it allows.
  helm template kumonren ../admission --namespace kumonren --kube-version "${version#v}" \
    -f ../helm/kumonren/values.yaml -f - <<<"$values" | kube apply -f - >/dev/null
  old="$(kube get pods -l app.kubernetes.io/component=hub -o name)"
  # All values anew: with reused values a null does not take a list away.
  set_launcher_value --reset-values -f <(printf '%s' "$values")
  kube rollout status deployment/kumonren-hub --timeout 120s >/dev/null
  # The old pod may still terminate, and a tunnel would lead to it. The names are
  # separate arguments.
  # shellcheck disable=SC2086
  kube wait --for=delete $old --timeout 60s >/dev/null 2>&1 ||
    [ -z "$(kube get $old --ignore-not-found -o name)" ] || fail 'the old hub pod is still there'
  xargs -r kill <"$tunnels" 2>/dev/null || true
  : >"$tunnels"
  sleep 3
  tunnel kumonren-hub 4001 4000 /healthz
  tunnel kumonren-launcher 4101 4100 /readyz
}
# A pod that starts anew takes the image of the agent, on the same disk.
OTHER_DISK=works
kube exec deployment/kumonren-engine -- sh -ec 'test -n "$KUMONREN_HUB_URL" && test -z "${LAUNCHER_TOKEN+x}"'
echo "ok: the engine has no launcher token"
( . ../agent-smoke.sh )
( . ./no-sandbox-smoke.sh )
( . ./mcp-smoke.sh )
( . ./web-smoke.sh )
./metrics-smoke.sh
echo "kind smoke: ok"
