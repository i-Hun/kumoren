# Kumonren

An open-source agent harness for companies. Every employee gets a personal agent with memory, teams get shared agents, and the company keeps control of rights, spending and actions. It runs on the company's own Kubernetes, or on one computer with plain Docker. Apache-2.0, no paid edition.

**State: skeleton.** The hub assigns turns to engines and calls OpenAI-compatible models. Compose and kind use a stand-in model. Compose compares reports by default. Without reports, Helm runs a personal agent with a sandbox launcher. See the [roadmap](docs/ROADMAP.md).

## Run it

The [guide](docs/guide/README.md) says how to install, run and use it. To try it on one computer you need Docker 28 with Compose, on Linux 6.2 or newer:

```sh
./deploy/compose/up.sh      # builds and starts everything
./deploy/compose/smoke.sh   # sends messages and checks the answers
./deploy/compose/sandbox-smoke.sh   # tries what a sandbox allows; needs jq
```

The hub listens on `127.0.0.1:4000` only. First start writes secrets and model settings to `deploy/compose/.env`.

Open [the web UI](http://127.0.0.1:4000/app/) and sign in with `KUMONREN_TOKEN`. Ask to compare the reports. A session ends after 30 idle minutes.

The same in Kubernetes, in a throwaway cluster on your computer. You also need kind, kubectl, Helm and jq.

```sh
./deploy/kind/up.sh         # creates the cluster, builds and installs the chart
./deploy/kind/smoke.sh      # checks the hub and the sandboxes
```

To install your own code see [the guide](docs/guide/install.md#in-kubernetes). A real cluster needs PostgreSQL 18 and an S3 bucket. Make the namespace and the Secret that [values.yaml](deploy/helm/kumonren/values.yaml) describes, then install the chart with two reports to compare, in the format of [these examples](deploy/compose/reports):

```sh
VERSION=0.2.0
kubectl --namespace kumonren create configmap reports --from-file=a.json --from-file=b.json
helm install kumonren oci://ghcr.io/i-hun/charts/kumonren --version "$VERSION" --namespace kumonren \
  --set hub.reportsConfigMap=reports
```

Without `hub.reportsConfigMap` the personal agent answers. Only `launcher.enabled` gives it commands and files.

Releases before 0.2.0 have the old name of the product, and 0.2.0 does not upgrade them.

Every tag `v*.*.*` publishes this chart and its images, `ghcr.io/i-hun/kumonren-{hub,engine,launcher,migrate,sandbox}`, for linux/amd64. For `launcher.enabled`, use a dedicated namespace, install the administrator policy first and [check admission](deploy/dev.example.yaml). They need a network plugin that enforces NetworkPolicy, and only the cluster can limit their processes, with `podPidsLimit` of the kubelet.

## Develop

You need Gleam 1.19.2, Erlang/OTP 29, Elixir 1.20, rebar3, Python 3.11+ and a disposable PostgreSQL 18.

[Web UI settings](docs/adr/0036-web-ui-vue-nuxt-pinia.md#consequences).

```sh
export DATABASE_URL=postgres://postgres:postgres@127.0.0.1:5432/postgres
scripts/migrate.sh
(cd packages/sessions && gleam test)
python3 scripts/check_code.py
```

## Read

1. [Vision](docs/VISION.md): for whom, what is inside, what is not.
2. [Architecture](docs/ARCHITECTURE.md): parts, trust borders, main flow.
3. [Code](docs/CODE.md): modules, slices, rules and how CI enforces them.
4. [Roadmap](docs/ROADMAP.md): stages and their acceptance.
5. [References](docs/REFERENCES.md): what we take from other projects.
6. [Decisions](docs/adr/README.md): why it is so.
7. [Backup](docs/BACKUP.md) and restore.

Acceptance reports are in [`docs/acceptance/`](docs/acceptance/README.md).
