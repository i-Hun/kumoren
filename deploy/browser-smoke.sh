#!/bin/bash
# Offline, against an already built sandbox image. No mounts or host services.
set -euo pipefail
command=$(cat <<'SMOKE'
python3 - <<'PYTHON'
import os
import subprocess
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread

recipe = Path('/usr/local/share/kumonren/browser.md').read_text().split('```sh\n')[1].split('```')[0]
refused = set()

class Proxy(BaseHTTPRequestHandler):
    def do_CONNECT(self):
        self.send_error(403)
        refused.add(self.path)

class Site(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == '/':
            body = b'<form action="/result"><input name="q"><button>Submit</button></form>'
        elif self.path == '/result?q=sandbox+test':
            body = b'Submitted: sandbox test<img src="https://asset.invalid/image">'
        else:
            return self.send_error(404)
        self.send_response(200)
        self.send_header('Content-Type', 'text/html')
        self.end_headers()
        self.wfile.write(body)

def serve(handler):
    server = ThreadingHTTPServer(('127.0.0.1', 0), handler)
    Thread(target=server.serve_forever, daemon=True).start()
    return f'http://127.0.0.1:{server.server_port}'

proxy = serve(Proxy)

def visit(url, variable):
    env = {k: v for k, v in os.environ.items() if not k.lower().endswith('_proxy')}
    env.update(URL=url, no_proxy='localhost,127.0.0.1')
    env[variable] = proxy
    return subprocess.run(['bash', '-ec', recipe], env=env, text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT)

local = visit(serve(Site) + '/', 'HTTPS_PROXY')
assert local.returncode == 0 and 'Submitted: sandbox test' in local.stdout, local.stdout
png = Path('page.png').read_bytes()
assert png.startswith(b'\x89PNG\r\n\x1a\n') and png.endswith(b'IEND\xaeB`\x82') and len(png) <= 2_000_000
assert 'asset.invalid:443' in refused, refused
blocked = visit('https://denied.invalid/', 'https_proxy')
assert 'denied.invalid:443' in refused, refused
assert blocked.returncode != 0 and 'ERR_TUNNEL_CONNECTION_FAILED' in blocked.stdout, blocked.stdout
PYTHON
SMOKE
)
output=$(docker run --rm --pull=never --network none --read-only --cap-drop ALL \
  --security-opt no-new-privileges --pids-limit 512 --memory 1g --cpus 1 \
  --tmpfs /sandbox:uid=10001,gid=10001 --tmpfs /tmp:mode=1777 \
  "${1:-kumonren-sandbox}" run-command.sh 45 200000 "$command")
if [[ ${output##*$'\n'} != '0 0 0' ]]; then
  printf '%s\n' "$output" >&2
  exit 1
fi
echo 'browser smoke: ok'
