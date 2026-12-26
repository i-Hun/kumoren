# shellcheck shell=sh
# The namespace and new random secrets. up.sh and restore-drill.sh source it; they
# define `kube`.
create_secrets() {
  # In a subshell: restore-drill.sh has a `secret` of its own.
  (
  secret() { od -An -N32 -tx1 /dev/urandom | tr -d ' \n'; }
  password="$(secret)"
  garage="$(secret)"
  kube apply -f - <<END
apiVersion: v1
kind: Namespace
metadata:
  name: kumonren
  labels:
    pod-security.kubernetes.io/enforce: restricted
---
apiVersion: v1
kind: Secret
metadata:
  name: postgres
stringData:
  POSTGRES_PASSWORD: $password
---
apiVersion: v1
kind: Secret
metadata:
  name: garage
stringData:
  KEY: $garage
---
apiVersion: v1
kind: Secret
metadata:
  name: kumonren
stringData:
  DATABASE_URL: postgres://kumonren:$password@postgres:5432/kumonren
  KUMONREN_TOKEN: $(secret)
  KUMONREN_ENGINE_TOKEN: $(secret)
  KUMONREN_TURN_KEY: $(secret)
  LAUNCHER_TOKEN: $(secret)
  KUMONREN_S3_URL: "http://garage:3900"
  KUMONREN_S3_REGION: "garage"
  KUMONREN_S3_BUCKET: "kumonren"
  KUMONREN_S3_ACCESS_KEY: "GK6b756d6f6e72656e2d67617261676531"
  KUMONREN_S3_SECRET_KEY: $garage
  KUMONREN_MCP_SECRET: $(secret)
  KUMONREN_MCP_SESSION_KEY: $(secret)
  SEARXNG_SECRET: $(secret)
  KUMONREN_MODEL_URL: "http://provider:8080/v1"
  KUMONREN_MODEL_KEY: $(secret)
  KUMONREN_MODEL_TIMEOUT_SECONDS: "30"
  KUMONREN_MODEL: "synthetic-model"
  KUMONREN_MODEL_PROFILE: "guided"
  KUMONREN_PRICE_VERSION: "synthetic-1"
  KUMONREN_INPUT_PRICE: "1000000"
  KUMONREN_OUTPUT_PRICE: "1000000"
  KUMONREN_MAX_OUTPUT_TOKENS: "1000"
  KUMONREN_CONTEXT_TOKENS: "32000"
  KUMONREN_BUDGET_MICRO: "1000000"
  KUMONREN_TURN_LIMIT_MICRO: "100000"
  KUMONREN_TURN_REQUEST_LIMIT: "12"
END
  )
}
