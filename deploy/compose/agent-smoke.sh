#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
. ./.env
KUMONREN_URL=http://127.0.0.1:4000
LAUNCHER_URL=http://127.0.0.1:4100
personal() { docker compose -f compose.yaml -f personal.yaml "$@"; }
provider_admin() {
  personal exec -T provider curl -fsS -m 15 -X "$1" "http://127.0.0.1:8080$2" \
    -H 'content-type: application/json' ${3:+-d "$3"}
}
kill_engine() { personal kill engine; }
hub_operator() { personal exec -T hub /app/entrypoint.sh run "$@"; }
idle() { # [SECONDS]: starts a new launcher with this limit or the one of .env
  if [ $# -gt 0 ]; then export SANDBOX_IDLE_SECONDS="$1"; else unset SANDBOX_IDLE_SECONDS; fi
  personal up --detach --no-deps --wait launcher >/dev/null 2>&1
}
allow() { SANDBOX_HOSTS="$1" personal up --detach --no-deps --wait launcher >/dev/null 2>&1; }
revive_engine() { personal up --detach --no-deps --force-recreate --wait engine; }

# A registry on this computer, so that the images of the choice have a digest.
registry=127.0.0.1:5005
# It runs inside `$(...)`, where `set -e` is off, so each step returns its error.
pinned() { # NAME
  local pushed= reference
  docker inspect smoke-registry >/dev/null 2>&1 ||
    docker run --detach --name smoke-registry -p "$registry:5000" \
      registry:2@sha256:a3d8aaa63ed8681a604f1dea0aa03f100d5895b6a58ace528858a7b332415373 >/dev/null ||
    return 1
  printf 'FROM kumonren-sandbox\nUSER root\nRUN echo made-of-%s > /etc/kumonren-image\nUSER 10001:10001\n' "$1" |
    docker build --quiet --tag "$registry/$1:smoke" - >/dev/null || return 1
  for _ in {1..10}; do
    if docker push --quiet "$registry/$1:smoke" >/dev/null; then
      pushed=yes
      break
    fi
    sleep 1
  done
  [[ -n "$pushed" ]] || return 1
  reference=$(docker image inspect --format '{{index .RepoDigests 0}}' "$registry/$1:smoke") || return 1
  [[ "$reference" == *@sha256:?* ]] || return 1
  echo "$reference"
}
offer() { SANDBOX_IMAGES="$1" SANDBOX_SIZES="$2" personal up --detach --no-deps --wait hub launcher >/dev/null 2>&1; }
# OpenShell keeps the image that a sandbox was made with.
OTHER_DISK=refused

trap 'docker rm --force smoke-registry >/dev/null 2>&1; docker compose up --detach --no-deps --force-recreate --wait hub engine launcher' EXIT
personal up --detach --no-deps --force-recreate --wait hub engine
personal exec -T engine sh -ec 'test -n "$KUMONREN_HUB_URL" && test -z "${LAUNCHER_TOKEN+x}"'
echo "ok: the engine has no launcher token"
( . ../agent-smoke.sh )
./programs-smoke.sh
( . ../trigger-smoke.sh )
