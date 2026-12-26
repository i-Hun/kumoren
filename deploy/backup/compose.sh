# shellcheck shell=bash
# shellcheck disable=SC2034,SC2154 # common.sh sets and reads the shared names
# The adapter for deploy/compose, sourced by common.sh, which says what each
# function does.
compose_dir="$(cd "$here/../compose" && pwd)"
# Where OpenShell keeps its database, its keys and what sandboxes sign in with.
gateway_dir=/var/lib/kumonren-openshell
shared=''
# The settings that a backup copies. Only these: a new setting may be a secret.
settings="KUMONREN_MODEL_URL KUMONREN_MODEL_TIMEOUT_SECONDS KUMONREN_CLAIM_SECONDS KUMONREN_TURNS_PER_PERSON
  KUMONREN_KEEP_CONVERSATIONS_DAYS KUMONREN_KEEP_MEMORY_DAYS
  KUMONREN_MODEL KUMONREN_MODEL_PROFILE KUMONREN_MODEL_IMAGE_TOKENS KUMONREN_REASONING_EFFORT KUMONREN_PROMPT_CACHE KUMONREN_CACHED_INPUT_PRICE KUMONREN_CACHE_WRITE_PRICE KUMONREN_PRICE_VERSION
  KUMONREN_INPUT_PRICE KUMONREN_OUTPUT_PRICE KUMONREN_MAX_OUTPUT_TOKENS KUMONREN_CONTEXT_TOKENS
  KUMONREN_BUDGET_MICRO KUMONREN_TURN_LIMIT_MICRO KUMONREN_TURN_REQUEST_LIMIT
  KUMONREN_APPROVAL_SECONDS KUMONREN_ENGINE_CONCURRENCY KUMONREN_ENGINE_STEER_POLICY
  KUMONREN_OIDC_ISSUER KUMONREN_OIDC_CLIENT_ID KUMONREN_OIDC_SCOPES KUMONREN_PUBLIC_URL
  KUMONREN_OIDC_PARAMS KUMONREN_OIDC_REQUIRED_CLAIM KUMONREN_SCIM_GROUPS KUMONREN_SCIM_CLAIM
  KUMONREN_MATTERMOST_URL KUMONREN_WEBHOOK_HOSTS KUMONREN_SKILL_GIT_HOSTS SANDBOX_HOSTS SANDBOX_IDLE_SECONDS COMPOSE_FILE
  KUMONREN_MEMORY_ENGINE KUMONREN_HINDSIGHT_URL KUMONREN_EMBEDDINGS_URL KUMONREN_RERANKER_URL
  KUMONREN_TRANSCRIPTION_URL KUMONREN_TRANSCRIPTION_MODEL KUMONREN_TRANSCRIPTION_PRICE
  KUMONREN_SPEECH_URL KUMONREN_SPEECH_MODEL KUMONREN_SPEECH_VOICE KUMONREN_SPEECH_PRICE
  KUMONREN_IMAGE_GENERATION_URL KUMONREN_IMAGE_GENERATION_MODEL KUMONREN_IMAGE_GENERATION_PRICE"
# shellcheck source=../compose/secrets.sh
. "$compose_dir/secrets.sh"
# The key that is only accepted while keys change is as old as the others.
old_secrets="${own_secrets:?} KUMONREN_TURN_KEY_OTHER"
# Opens the keys of MCP servers in the restored database, so a new one is wrong.
# Compose never starts without it, and a backup from before it does not name it.
kept_secret=KUMONREN_MCP_SECRET

compose() { (cd "$compose_dir" && docker compose "$@"); }

is_one_of() { # NAME LIST
  local one
  for one in $2; do
    [ "$1" != "$one" ] || return 0
  done
  return 1
}

in_environment() { printenv "$1" >/dev/null; }
in_env_file() { grep -qs "^$1=" "$compose_dir/.env"; }

close_platform() { [ -z "$shared" ] || rm -rf -- "${shared:?}"; }

open_launcher() {
  LAUNCHER_URL=http://127.0.0.1:4100
  LAUNCHER_TOKEN="$(sed -n 's/^LAUNCHER_TOKEN=//p' "$compose_dir/.env")"
  [ -n "$LAUNCHER_TOKEN" ] || fail "no LAUNCHER_TOKEN in $compose_dir/.env"
}

# Only the containers know the name of the service, and it has no port outside.
reach_bucket() {
  local container address
  [ "$S3_URL" = http://garage:3900 ] || return 0
  container="$(compose ps --quiet garage)"
  address="$(docker inspect --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' \
    "${container:?garage does not run}")"
  S3_URL="http://$address:3900"
}

in_sandbox() {
  local called="$1" container
  shift
  # OpenShell takes 19 characters: `called` of packages/sandbox does the same.
  [ "${#called}" -le 19 ] || called="h-$(printf %s "$called" | sha256sum | cut -c 1-17)"
  container="$(docker ps --quiet --filter "label=openshell.ai/sandbox-name=$called" \
    --filter label=openshell.ai/isolation-role=sandbox)"
  [[ $container =~ ^[0-9a-f]+$ ]] || fail "not one container of the sandbox: '$container'"
  docker exec --interactive --user 10001:10001 "$container" "$@"
}

check_dump() { compose exec -T postgres pg_restore --file /dev/null; }

# Backup

open_database() { :; }
# The index of the memory engine `postgres` is built again from the records.
dump_database() {
  compose exec -T postgres pg_dump -U kumonren -Fc --exclude-table-data=memory.vector kumonren </dev/null
}
hub_command() { compose exec -T hub /app/entrypoint.sh run "$@" </dev/null; }
hub_shell() { compose exec -T hub sh -c "$1" </dev/null; }

copy_settings() {
  local line name
  while IFS= read -r line || [ -n "$line" ]; do
    [[ $line =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]] || continue
    name="${BASH_REMATCH[1]}"
    # An address may hold a password: https://user:password@host.
    if [[ ${BASH_REMATCH[2]} != *@* ]] && is_one_of "$name" "$settings"; then
      printf '%s\n' "$line"
    else
      printf '# left out: %s\n' "$name"
    fi
  done <"$compose_dir/.env" >"$1/config.env"
}

# Restore

check_clean() {
  local name missing='' volume
  [ -f "$1/config.env" ] || fail "$1 is no backup of Compose"
  for name in $old_secrets; do
    # Compose prefers the environment to the file.
    ! in_environment "$name" || fail "$name is set in the environment, but a restore makes new secrets"
    ! in_env_file "$name" ||
      fail "$compose_dir/.env has $name of an earlier installation: move the file away"
  done
  # shellcheck disable=SC2013 # names without spaces
  for name in "$kept_secret" $(sed -n "s/^# left out: //p" "$1/config.env" | grep -vx "$kept_secret"); do
    if ! is_one_of "$name" "$old_secrets" && ! in_environment "$name" && ! in_env_file "$name"; then
      missing+=" $name"
    fi
  done
  [ -z "$missing" ] ||
    fail "a backup holds no secrets. Write these into a new $compose_dir/.env first:$missing"
  volume="$(docker volume ls --quiet --filter "label=com.docker.compose.project=${COMPOSE_PROJECT_NAME:-kumonren}" \
    --filter label=com.docker.compose.volume=postgres)"
  [ -z "$volume" ] || fail "there is a database already, in the volume $volume"
  [ -z "$(docker ps --all --quiet --filter label=openshell.ai/sandbox-name)" ] ||
    fail "there are containers of sandboxes: remove them first"
  # Its keys would let an old sandbox in.
  [ ! -e "$gateway_dir" ] || fail "$gateway_dir is left of an earlier installation"
}

start_database() {
  (
    cd "$compose_dir" || exit
    touch .env
    # The operator may have left the last line open.
    [ -z "$(tail -c 1 .env)" ] || echo >>.env
    add_secrets
    while IFS= read -r line; do
      [[ $line != '#'* ]] || continue
      add "${line%%=*}" "${line#*=}"
    done <"$1/config.env"
    docker build -f ../sandbox.Dockerfile -t kumonren-sandbox ../..
  )
  compose build migrate hub engine launcher
  compose up --detach --wait postgres
}

database_answer() { compose exec -T postgres psql -U kumonren -d kumonren -XAtc "$1" </dev/null; }

load_database() {
  compose exec -T postgres pg_restore -U kumonren -d kumonren --no-owner --no-acl \
    --exit-on-error --single-transaction
}

migrate() { compose run --rm --no-deps -T migrate </dev/null; }

# A container for one command of the hub: no server starts.
hub_alone() { compose run --rm --no-deps -T "$@" </dev/null; }

mark_restored() {
  if [ $# -eq 0 ]; then
    hub_alone hub restored --without-rights
  else
    # The user of the image has to read the file, but nobody else on this
    # computer: only its owner may enter the directory.
    shared="$(mktemp -d)"
    install -m 0444 "$1" "$shared/rights.tsv"
    hub_alone --volume "$shared/rights.tsv:/rights.tsv:ro" hub restored /rights.tsv
  fi
}

restored_shell() {
  compose up --detach --wait garage
  hub_alone --entrypoint sh hub -c "$1"
}

restored_command() { hub_alone hub "$@"; }

start_launcher() {
  compose up --detach --wait launcher
  open_launcher
}

start_rest() { compose up --detach --wait hub engine provider launcher mcp-gateway; }
