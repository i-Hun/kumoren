# What a sandbox holds: tools for the model and the script that runs a command.
# Build from the repository root: docker build -f deploy/sandbox.Dockerfile .
FROM debian:13-slim
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
      ca-certificates curl diffutils file git jq less patch procps python3 python3-venv ripgrep unzip zip \
      chromium chromium-driver python3-selenium fonts-liberation \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --uid 10001 --home-dir /sandbox --no-create-home --shell /bin/bash agent \
    && install -d -o agent -g agent /sandbox
COPY deploy/sandbox/run-command.sh /usr/local/bin/run-command.sh
COPY docs/guide/browser.md /usr/local/share/kumonren/browser.md
# OpenShell keeps the files of /sandbox and refuses an image that runs as root.
USER 10001:10001
WORKDIR /sandbox
ENV HOME=/sandbox
