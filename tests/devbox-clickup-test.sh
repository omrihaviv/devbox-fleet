#!/usr/bin/env bash
# No network or real credentials. Exercise the actual stdio filter and menu.
set -euo pipefail
fail() { echo "FAIL: $*" >&2; exit 1; }
assert_contains() { rg -q --fixed-strings -- "$1" "$2" || fail "missing $1 in $2"; }
repo="$(cd "$(dirname "$0")/.." && pwd)"
helper="$repo/scripts/devbox-integrations"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export HOME="$work/home" PATH="$work/bin:/usr/bin:/bin" DEVBOX_INSTALL_DIR="$repo/scripts"
mkdir -p "$HOME" "$work/bin"
cd "$HOME"
root="$HOME/.local/share/clickup-mcp"
token="$root/auth/mcp-remote-v1/69d942121d8140e3ab7b596b16eaf692_tokens.json"
cat > "$work/bin/npm" <<'NPM'
#!/bin/bash
set -eu
[ "$1" = ci ] && [[ " $* " == *" --ignore-scripts "* ]] || exit 10
echo install >> "$HOME/installs"
[ -z "${FAIL_INSTALL:-}" ] || exit 1
dist=node_modules/mcp-remote/dist
mkdir -p "$dist"
cat > "$dist/client.js" <<'JS'
const fs = require('node:fs');
if (process.argv.includes('--no-oauth') || !process.argv.includes('--auth-timeout')) process.exit(2);
if (process.env.FAIL_AUTH) process.exit(1);
const auth = process.env.MCP_REMOTE_CONFIG_DIR + '/mcp-remote-v1';
fs.mkdirSync(auth, {recursive: true});
const key = require('node:crypto').createHash('md5').update(process.argv[2]).digest('hex');
fs.writeFileSync(auth + '/' + key + '_tokens.json',
                 '{"access_token":"fake-secret","requested_scope":"read write","scope":"read write"}');
console.error('Connected successfully!');
console.error('fake-secret');
JS
cat > "$dist/proxy.js" <<'JS'
const args = process.argv;
if (process.env.REJECT_TOKEN) {
  if (!args.includes('--no-oauth')) require('node:fs').writeFileSync('browser-opened', '');
  process.exit(1);
}
if (args.includes('--static-oauth-client-metadata') || args.join(' ').includes('fake-secret') ||
    args[args.indexOf('--header')+1] !== 'Authorization: Bearer ${CLICKUP_MCP_TOKEN}' ||
    process.env.CLICKUP_MCP_TOKEN !== 'fake-secret') process.exit(2);
console.log('non-JSON diagnostic');
const options = { type: 'object' };
const tools = ['get_user','create_task','update_task','delete_task','execute_operator','new_write',
               'prepare_brain_upload','create_task_comment'].map(k => ({name:'clickup_'+k,inputSchema:options}));
require('node:readline').createInterface({input:process.stdin}).on('line', line => {
  const m = JSON.parse(line);
  const result = m.method === 'tools/list' ? {tools} : {forwarded:m.params.name};
  console.log(JSON.stringify({jsonrpc:'2.0',id:m.id,result}));
});
JS
NPM
chmod +x "$work/bin/npm"
cat > "$work/bin/harness" <<'PY'
#!/usr/bin/python3
from pathlib import Path
import json,os,sys
cli=Path(sys.argv[0]).name
cmd=sys.argv[1:]
assert cmd[0]=='mcp'
if sys.stdin.isatty(): Path('inherited-tty').touch()
if cli=='claude': assert '--scope' in cmd and 'user' in cmd
if cmd[1]=='add' and os.environ.get('FAIL_ADD')==cli: sys.exit(1)
file=Path({'codex':'.codex/config.toml','agy':'.gemini/config/mcp_config.json','claude':'.claude.json'}[cli])
file.parent.mkdir(parents=True,exist_ok=True)
if cli=='codex':
    file.write_text('[mcp_servers.clickup]\ncommand = '+json.dumps(cmd[-1])+'\n' if cmd[1]=='add' else '')
else:
    text=file.read_text() if file.exists() else '{}'
    d={} if cli=='agy' and not text.strip() else json.loads(text)
    servers=d.setdefault('mcpServers',{})
    if cmd[1]=='add':
        assert 'clickup' not in servers
        servers['clickup']={'command':cmd[-1]}
    else: del servers['clickup']
    file.write_text(json.dumps(d))
PY
chmod +x "$work/bin/harness"
for cli in agy claude codex; do ln -s harness "$work/bin/$cli"; done
"$helper" clickup
"$helper" clickup
[ "$(wc -l < installs)" -eq 1 ] || fail 'repeat download'
[ -x "$root/serve" ] && [ ! -e "$root/auth" ] || fail 'silent sign-in or no bridge'
[ ! -e .codex ] && [ ! -e .gemini ] && [ ! -e .claude.json ] || fail 'registered without consent'
if printf '5\n' | FAIL_AUTH=1 "$helper" login > out 2>&1; then fail 'failed login accepted'; fi
[ ! -e .codex ] || fail 'registered after failed login'
echo '{"mcpServers":{"other":{"command":"keep"}}}' > .claude.json
mkdir -p .gemini/config
echo '{broken' > .gemini/config/mcp_config.json
if printf '5\n' | "$helper" login > out 2>&1; then fail 'accepted malformed Antigravity config'; fi
[ ! -e "$root/auth" ] || fail 'signed in before checking Antigravity config'
assert_contains '{broken' .gemini/config/mcp_config.json
: > .gemini/config/mcp_config.json
# A pipe hides the terminal that can stop Claude in timeout's background group.
python3 - "$repo/scripts/devbox-onboard" <<'PY'
import os, pty, subprocess, sys
master, terminal = pty.openpty()
os.write(master, b'5\n')
with open('out', 'w') as output:
    subprocess.run(['bash', sys.argv[1], '--integrations'], stdin=terminal, stdout=output,
                   stderr=subprocess.STDOUT, check=True, timeout=10)
PY
[ ! -e inherited-tty ] || fail 'MCP registration inherited the onboarding terminal'
if grep -q fake-secret out; then fail 'raw OAuth logs exposed'; fi
for f in .codex/config.toml .claude.json .gemini/config/mcp_config.json; do assert_contains "$root/serve" "$f"; done
printf '5\n' | "$helper" login > out 2>&1
"$helper" clickup
[ -s "$token" ] || fail 'lost token'
# Failed upgrades must preserve the old working bridge and the OAuth cache.
echo '{}' > "$root/runtime/package-lock.json"
FAIL_INSTALL=1 "$helper" clickup > out 2>&1
assert_contains 'keeping previous bridge' out
[ -x "$root/serve" ] || fail 'failed install lost bridge'
"$helper" clickup
[ -s "$token" ] || fail 'upgrade lost login'
if REJECT_TOKEN=1 "$root/serve" </dev/null >out 2>&1; then fail 'accepted rejected login'; fi
[ ! -e browser-opened ] || fail 'proxy attempted automatic sign-in'
if grep -q fake-secret out; then fail 'proxy exposed token'; fi
mv "$token" "$root/auth/mcp-remote-v1/other_tokens.json"
if "$root/serve" </dev/null >out 2>&1; then fail 'used unrelated token'; fi
mv "$root/auth/mcp-remote-v1/other_tokens.json" "$token"
python3 - "$root/serve" <<'PY'
import json,subprocess,sys
with subprocess.Popen(['timeout','10',sys.argv[1]],text=True,stdin=subprocess.PIPE,stdout=subprocess.PIPE) as p:
    def call(method,name=''):
        p.stdin.write(json.dumps(dict(jsonrpc='2.0',id=1,method=method,params=dict(name=name)))+'\n')
        p.stdin.flush()
        return json.loads(p.stdout.readline())
    allowed={'clickup_get_user','clickup_create_task','clickup_update_task'}
    p.stdin.write('invalid JSON\nnull\n')
    assert {t['name'] for t in call('tools/list')['result']['tools']} == allowed
    for name in allowed: assert call('tools/call',name)['result']['forwarded']==name
    for verb in ('delete_task','execute_operator','new_write','prepare_brain_upload','create_task_comment'):
        assert 'error' in call('tools/call','clickup_'+verb)
    p.stdin.close()
    assert p.wait()==0
PY
"$helper" disconnect clickup
[ ! -e "$root/auth" ] || fail 'left a credential cache'
assert_contains keep .claude.json
"$helper" clickup
for f in .codex/config.toml .claude.json .gemini/config/mcp_config.json; do
  if grep -q clickup "$f"; then fail 'reconnected after logout'; fi
done
if printf '5\n' | FAIL_ADD=claude "$helper" login > out 2>&1; then fail 'partial registration accepted'; fi
assert_contains claude out
printf '5\n' | "$helper" login > out 2>&1
assert_contains "$root/serve" .claude.json
"$helper" disconnect clickup
echo '{"mcpServers":{"clickup":{"command":"personal"}}}' > .claude.json
if printf '5\n' | "$helper" login > out 2>&1; then fail 'took over personal MCP'; fi
"$helper" disconnect clickup
assert_contains personal .claude.json
[ ! -e "$root/auth" ] || fail 'signed in before conflict check'
unlink "$root/serve"
echo custom > "$root/serve"
"$helper" clickup > out 2>&1
assert_contains 'preserving personal' out
assert_contains custom "$root/serve"
echo "PASS: devbox-clickup"
