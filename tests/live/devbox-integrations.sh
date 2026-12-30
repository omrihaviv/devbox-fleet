#!/usr/bin/env bash
# Opt-in vendor contract check. Downloads and runs real installers as the
# current developer, isolated from the checkout, personal config and tokens.
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
fail() { echo "FAIL: $*" >&2; exit 1; }
[ "$(id -u)" -ne 0 ] || fail "run this as a regular user"
work="$(mktemp -d)"
trap 'rm -r "$work"' EXIT
cd "$work"

for pass in install update; do
  for tool in sentry cx hog gh clickup; do
    env -i HOME="$work" PATH=/usr/bin:/bin LANG=C.UTF-8 \
      "$repo/scripts/devbox-integrations" "$tool" </dev/null 2>&1 | tee "$tool.log"
    if grep -q '^WARN:' "$tool.log"; then fail "$pass $tool warned"; fi
    if [ "$tool" = clickup ]; then
      [ -x .local/share/clickup-mcp/serve ] || fail "missing ClickUp bridge"
      [ ! -e .local/share/clickup-mcp/auth ] || fail "unexpected ClickUp authentication"
    elif [ "$tool" = gh ]; then
      [ ! -e .local/bin/gh ] || fail "shadowed system gh"
      [ -s .agents/skills/gh/references/auth.md ] || fail "missing gh references"
    else
      [ -x ".local/bin/$tool" ] || fail "$tool missing"
    fi
  done
  [ -x .local/bin/hog-worker ] || fail "missing hog-worker"
  [ ! -e .local/bin/sentry-cli ] || fail "unexpected compatibility shim"
  for name in sentry-cli cx-telemetry-querying integration-mcp querying-posthog-data gh; do
    [ ".claude/skills/$name/SKILL.md" -ef ".agents/skills/$name/SKILL.md" ] || fail "$name missing"
    [ -s ".local/share/devbox-integrations/$name" ] || fail "$name unmanaged"
  done
  [ "$(find . -name SKILL.md | wc -l)" -eq 5 ] || fail "unexpected skill copies"
  jq -e '.entries == [{"path":"~/.agents/skills"}]' .gemini/config/skills.json >/dev/null
  grep -qx 'auto_update_skills = false' .cx/config.toml || fail "cx bulk updates enabled"
done

# Exercise the pinned proxy against a rejected grant, without a real login.
env -i HOME="$work" PATH=/usr/bin:/bin python3 - <<'PY'
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import hashlib, json, subprocess, threading

requests = []
class Reject(BaseHTTPRequestHandler):
    def do_POST(self):
        requests.append((self.path, self.headers.get("Authorization")))
        self.rfile.read(int(self.headers.get("Content-Length", 0)))
        self.send_response(401)
        self.send_header("WWW-Authenticate", 'Bearer error="invalid_token"')
        self.end_headers()

with HTTPServer(("127.0.0.1", 0), Reject) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    url = f"http://127.0.0.1:{server.server_port}/mcp"
    root = Path(".local/share/clickup-mcp")
    launcher = root / "runtime/serve"
    source = launcher.read_text()
    assert "https://mcp.clickup.com/mcp" in source
    launcher.write_text(source.replace("https://mcp.clickup.com/mcp", url))
    cache = root / "auth/mcp-remote-v1"
    cache.mkdir(parents=True)
    key = hashlib.md5(url.encode()).hexdigest()
    (cache / f"{key}_tokens.json").write_text('{"access_token":"fake-revoked"}')
    with subprocess.Popen([launcher], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, text=True) as proxy:
        msg = dict(jsonrpc="2.0", id=1, method="initialize", params=dict(
            protocolVersion="2025-06-18", capabilities={}, clientInfo=dict(name="test", version="1")))
        proxy.stdin.write(json.dumps(msg) + "\n")
        proxy.stdin.flush()
        try:
            assert proxy.wait(timeout=10) == 1
        finally:
            if proxy.poll() is None:
                proxy.kill()
        assert "fake-revoked" not in proxy.stdout.read() + proxy.stderr.read()
    assert requests == [("/mcp", "Bearer fake-revoked")]
PY
echo "PASS: live devbox-integrations"
