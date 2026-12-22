#!/usr/bin/env bash
# Checks the running service and the public site after a deploy. Read-only.
set -euo pipefail

cd "$(dirname "$0")/.."
APP_PORT=$(sed -n 's/^APP_PORT=//p' .env)
PUBLIC=${PUBLIC_ORIGIN:-https://julia.micutu.com}

test "$(stat -c '%a' .env)" = "600" || { echo ".env must have mode 600"; exit 1; }

for _ in $(seq 1 120); do
  curl -fsS "http://127.0.0.1:${APP_PORT}/health" >/dev/null 2>&1 && break
  sleep 1
done
curl -fsS "http://127.0.0.1:${APP_PORT}/health" | jq -e '.storage == "postgres" and .status == "ok"' >/dev/null
echo "service: healthy, using Postgres"

check() {  # path, expected content type
  local got
  got=$(curl -sS -m 30 -o /dev/null -w '%{http_code} %{content_type}' "$PUBLIC$1")
  case "$got" in
    "200 $2"*) echo "ok   $1" ;;
    *) echo "FAIL $1: $got"; failed=1 ;;
  esac
}
failed=0
for page in / /heat /reaction-diffusion /double-pendulum /benchmarks; do check "$page" text/html; done
check /health application/json
check /api/runs application/json
check /sitemap.xml application/xml
check "/render/julia.png?w=200&h=150" image/png
check /render/heat.png image/png
check /sim/double-pendulum application/octet-stream
test "$(curl -sS -m 30 -o /dev/null -w '%{http_code}' -I "$PUBLIC/")" = 200 || { echo "FAIL HEAD /"; failed=1; }
systemctl is-active --quiet julia-benchmark-lab.service || { echo "FAIL service is not active"; failed=1; }
exit $failed
