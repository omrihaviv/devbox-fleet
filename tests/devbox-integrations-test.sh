#!/usr/bin/env bash
# Exercise the runtime helper with real files and offline vendor commands.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
helper="$repo/scripts/devbox-integrations"
fail() { echo "FAIL: $*" >&2; exit 1; }
assert_contains() { rg -q --fixed-strings -- "$1" "$2" || fail "missing $1 in $2"; }

work="$(mktemp -d)"
trap 'rm -r "$work"' EXIT
export HOME="$work/home" PATH="$work/fake:/usr/bin:/bin" FIXTURE="$work"
mkdir -p "$work/fake" "$HOME"/{.claude/skills/synced,.gemini/config,.agents/skills/personal}
cd "$HOME"
printf '{"entries":[{"path":"custom"}],"other":42}\n' > .gemini/config/skills.json
echo personal > .agents/skills/personal/SKILL.md
echo synced > .claude/skills/synced/keep
cat > "$work/fake/timeout" <<'FAKE'
#!/bin/bash
set -eu
if [ -n "${SLOW_INSTALL:-}" ] && [ "$4" = bash ]; then
  exec /usr/bin/timeout -k 1 0.2 "${@:4}"
fi
exec /usr/bin/timeout "$@"
FAKE
chmod +x "$work/fake/timeout"
cat > "$work/fake/gh" <<'FAKE'
#!/bin/bash
set -eu
case "$*" in
  --version) printf 'gh version %s (2026-12-10)\nhttps://github.com/cli/cli/releases/tag/v%s\n' "$GH_RELEASE" "$GH_RELEASE" ;;
  'auth status --active --hostname github.com') [ -e "$FIXTURE/gh-auth" ] ;;
  'auth login --web --git-protocol https --hostname github.com')
    echo "gh $*" >> "$FIXTURE/logins"
    touch "$FIXTURE/gh-auth" ;;
  *) echo "unexpected gh $*" >&2; exit 2 ;;
esac
FAKE
chmod +x "$work/fake/gh"
cat > "$work/fake/curl" <<'FAKE'
#!/bin/bash
set -eu
echo "$*" >> "$FIXTURE/fetches"
[ -z "${OFFLINE:-}" ] || exit 22
case "$*" in
  *releases/latest*) echo "https://github.com/coralogix/cx-cli/releases/tag/v$RELEASE"; exit ;;
  *releases.posthog.com/hog/latest/manifest.json*) printf '{"version":"%s"}\n' "$RELEASE"; exit ;;
  *codeload.github.com/cli/cli/tar.gz/refs/tags/v"$GH_RELEASE")
    sub="cli-$GH_RELEASE/skills/gh"
    mkdir -p "$FIXTURE/$sub/references"
    printf 'name: gh\n%s\n' "$GH_RELEASE" > "$FIXTURE/$sub/SKILL.md"
    echo "$GH_RELEASE" > "$FIXTURE/$sub/references/auth.md"
    tar -C "$FIXTURE" -czf - "$sub"; exit ;;
  *codeload.github.com/coralogix/cx-cli/*)
    version=${*: -1}
    version=${version##*/v}
    sub="cx-cli-$version/skills/cx-telemetry-querying"
    mkdir -p "$FIXTURE/$sub"
    printf 'name: cx-telemetry-querying\n%s\n' "$version" > "$FIXTURE/$sub/SKILL.md"
    tar -C "$FIXTURE" -czf - "$sub"; exit ;;
  *cli.sentry.dev/install*) name=sentry ;;
  *get.coralogix.dev/cli*) name=cx ;;
  *posthog.com/install.sh*) name=hog ;;
  *) echo "unexpected download: $*" >&2; exit 2 ;;
esac
echo "name=$name"
cat <<'INSTALL'
set -eu
case "$name" in
  sentry) dir=$SENTRY_INSTALL_DIR; [[ "$*" == *--no-agent-skills* ]] ;;
  cx) dir=$CX_INSTALL_DIR; [ "$CX_VERSION" = "$RELEASE" ] ;;
  hog) dir=$HOG_INSTALL_DIR; [ "$HOG_VERSION" = "$RELEASE" ] ;;
esac
mkdir -p "$dir"
if [ -n "${SLOW_INSTALL:-}" ]; then
  echo "$dir" > "$FIXTURE/partial"
  touch "$dir/$name"
  sleep 3
fi
sed "s/@VERSION@/$RELEASE/g" "$FIXTURE/vendor" > "$dir/$name"
chmod +x "$dir/$name"
if [ "$name" = sentry ]; then echo "vendor shim" > "$dir/sentry-cli"; fi
if [ "$name" = hog ]; then cp "$dir/hog" "$dir/hog-worker"; fi
INSTALL
FAKE
chmod +x "$work/fake/curl"
cat > "$work/vendor" <<'VENDOR'
#!/bin/bash
set -eu
cli=$(basename "$0")
case "$*" in
  --help)
    case "$cli" in
      cx) echo 'Coralogix CLI' ;;
      hog) echo 'The PostHog command line' ;;
      sentry) echo '  sentry cli completion|setup|upgrade ...' ;;
    esac ;;
  --version) if [ "$cli" = cx ]; then printf 'cx '; fi; echo '@VERSION@' ;;
  'cli upgrade stable --method curl --no-agent-skills')
    [ -z "${OFFLINE:-}" ] || exit 1
    sed -i "s/@VERSION@/$RELEASE/g" "$0" ;;
  'cli setup '*|'skills add '*)
    if [ "$cli" = sentry ]; then
      dest=$HOME/.agents/skills; names=sentry-cli
    else
      dest=$PWD/.agents/skills; names="integration-mcp querying-posthog-data"
    fi
    for name in $names; do
      mkdir -p "$dest/$name"
      printf 'name: %s\n%s\n' "$name" "${SKILL_VERSION:-@VERSION@}" > "$dest/$name/SKILL.md"
    done ;;
  'api / --json --fields auth.scopes')
    [ "$cli" = sentry ] || exit 2
    [ -z "${FAIL_SCOPE_CHECK:-}" ] || exit 30
    [ -e "$FIXTURE/sentry-auth" ] || exit 10
    printf '{"body":{"auth":{"scopes":["event:read","%s"]}}}\n' "$(cat "$FIXTURE/sentry-auth")" ;;
  'auth status '*) if [ -e "$FIXTURE/$cli-auth" ]; then echo '{"authenticated":true}'; else exit 1; fi ;;
  'auth login '*|'auth refresh '*)
    [ "$cli" != hog ] || [ "$PWD" = "$HOME/work" ]
    [ "$cli" != "${FAIL_LOGIN:-}" ] || exit 1
    echo "$cli $*" >> "$FIXTURE/logins"
    echo "${GRANTED_SCOPE:-event:write}" > "$FIXTURE/$cli-auth" ;;
  'profiles add '*)
    echo "$cli $*" >> "$FIXTURE/logins"
    mkdir -p "$HOME/.cx/profiles"
    printf 'region = "us1"\n[oauth_tokens]\nvalue = "preserve"\n' > "$HOME/.cx/profiles/default.toml" ;;
  *) echo "unexpected $cli $*" >&2; exit 2 ;;
esac
VENDOR

export RELEASE=1.0.0 GH_RELEASE=2.107.0
[ -x "$helper" ] || fail "missing integration helper"
if OFFLINE=1 "$helper" cx >/dev/null 2>&1; then fail "missing binary must fail offline"; fi
mkdir -p .cx
printf 'auto_update_skills = true # vendor default\nread_only = false\n[other]\nauto_update_skills = true\n' > .cx/config.toml
for tool in sentry cx hog gh; do "$helper" "$tool"; done
[ ! -e .local/bin/gh ] || fail "shadowed system gh"
assert_contains "$GH_RELEASE" .agents/skills/gh/references/auth.md
[ ! -e .local/bin/sentry-cli ] || fail "Sentry shadowed the legacy CLI"
[ ! -e "$work/logins" ] || fail "convergence started authentication"
[ -x .local/bin/hog-worker ] || fail "missing PostHog worker"
for name in sentry-cli cx-telemetry-querying querying-posthog-data integration-mcp gh; do
  [ ".claude/skills/$name/SKILL.md" -ef ".agents/skills/$name/SKILL.md" ] || fail "skill discovery: $name"
done
jq -e '.other==42 and [.entries[].path]==["custom","~/.agents/skills"]' .gemini/config/skills.json >/dev/null
assert_contains personal .agents/skills/personal/SKILL.md
assert_contains synced .claude/skills/synced/keep
assert_contains 'auto_update_skills = false # vendor default' .cx/config.toml
assert_contains 'read_only = false' .cx/config.toml
assert_contains 'auto_update_skills = true' .cx/config.toml
sed -i '1s/false/true/' .cx/config.toml

# Repeating a converge must not reinstall current binaries, add duplicate
# discovery paths, or overwrite a locally edited skill or a real directory.
cp .gemini/config/skills.json "$work/manifest"
: > "$work/fetches"
echo local >> .agents/skills/integration-mcp/SKILL.md
unlink .claude/skills/querying-posthog-data
unlink .claude/skills/sentry-cli
mkdir .claude/skills/sentry-cli
echo mine > .claude/skills/sentry-cli/SKILL.md
for tool in sentry cx hog gh; do "$helper" "$tool"; done
assert_contains 'auto_update_skills = true # vendor default' .cx/config.toml
if grep -E 'install|codeload|get.coralogix' "$work/fetches"; then fail "redundant download"; fi
cmp .gemini/config/skills.json "$work/manifest"
[ -L .claude/skills/querying-posthog-data ] || fail "link not repaired"
assert_contains mine .claude/skills/sentry-cli/SKILL.md
SKILL_VERSION=1.0.1 "$helper" hog
assert_contains 1.0.1 .agents/skills/querying-posthog-data/SKILL.md
assert_contains local .agents/skills/integration-mcp/SKILL.md

# An existing developer can opt in separately. Declining leaves onboarding alone.
touch .devbox-onboarded
export DEVBOX_INSTALL_DIR="$repo/scripts"
printf '\n' | bash "$repo/scripts/devbox-onboard" --integrations > "$work/menu"
[ ! -e "$work/logins" ] || fail "empty selection must skip"
assert_contains '[a] All five' "$work/menu"
assert_contains '1 Sentry (read, resolve and update issues)' "$work/menu"
assert_contains 'write access for Sentry, GitHub and ClickUp' "$work/menu"
assert_contains '[r] Read-only integrations (2–3)' "$work/menu"

# Check provider selection without contacting any service or opening a browser.
python3 - "$helper" > "$work/choices" <<'PY'
import runpy, sys
from unittest.mock import patch

login = runpy.run_path(sys.argv[1])['login']
providers = ['sentry', 'cx', 'hog', 'gh', 'clickup']
for answer, expected in [('a', providers), ('all', providers), ('r', providers[1:3]),
                         ('read-only', providers[1:3]), ('R', providers[1:3]),
                         ('1,3,5', ['sentry', 'hog', 'clickup'])]:
    selected = []
    with patch("builtins.input", return_value=answer), patch.dict(login.__globals__, sign_in=selected.append):
        login()
    assert selected == expected, (answer, selected)
PY
if printf 'r,5\n' | "$helper" login > "$work/output" 2>&1; then fail "mixed shortcuts accepted"; fi
[ ! -e "$work/logins" ] || fail "invalid selection started login"
printf '1,3\n' | bash "$repo/scripts/devbox-onboard" --integrations
[ "$(wc -l < "$work/logins")" -eq 2 ] || fail "selection ignored"
scopes=project:read,org:read,event:read,member:read,team:read,alerts:read,event:write
grep -Fxq "sentry auth login --scope $scopes" "$work/logins" || fail "unexpected Sentry login scopes"
assert_contains 'hog auth login --read-only' "$work/logins"
printf 'r\n' | bash "$repo/scripts/devbox-onboard" --integrations
assert_contains 'cx profiles add default --oauth --region us1' "$work/logins"
python3 - <<'PY'
import tomllib, pathlib
p = pathlib.Path(".cx/profiles/default.toml")
cfg = tomllib.loads(p.read_text())
assert cfg['default_tier']=='frequent' and cfg['read_only'] is True
assert cfg['oauth_tokens']['value']=='preserve'
assert p.stat().st_mode & 0o777 == 0o600
PY
cp .cx/profiles/default.toml "$work/profile"
printf 'r\n' | bash "$repo/scripts/devbox-onboard" --integrations
[ "$(wc -l < "$work/logins")" -eq 3 ] || fail "existing login replaced"
[ ! -e "$work/gh-auth" ] || fail "read-only selection started GitHub login"
printf '4\n' | bash "$repo/scripts/devbox-onboard" --integrations
assert_contains 'gh auth login --web --git-protocol https --hostname github.com' "$work/logins"
printf '1,4\n' | bash "$repo/scripts/devbox-onboard" --integrations
[ "$(wc -l < "$work/logins")" -eq 4 ] || fail "working GitHub login replaced"

# Existing read-only grants require consent once. A failed probe must not
# start OAuth, and a successful browser flow must actually grant issue edits.
echo event:read > "$work/sentry-auth"
printf 'r\n' | "$helper" login
[ "$(wc -l < "$work/logins")" -eq 4 ] || fail "read-only shortcut started Sentry login"
if printf '1\n' | FAIL_SCOPE_CHECK=1 "$helper" login > "$work/output" 2>&1; then fail "scope error ignored"; fi
[ "$(wc -l < "$work/logins")" -eq 4 ] || fail "failed scope check triggered OAuth"
if printf '1\n' | GRANTED_SCOPE=event:read "$helper" login > "$work/output" 2>&1; then fail "read-only grant accepted"; fi
assert_contains 'event:write' "$work/output"
printf '1\n' | "$helper" login
grep -Fxq "sentry auth refresh --scope $scopes" "$work/logins" || fail "missing scope upgrade"
printf '1\n' | "$helper" login
echo event:admin > "$work/sentry-auth"
printf '1\n' | "$helper" login
[ "$(wc -l < "$work/logins")" -eq 6 ] || fail "replaced an existing Sentry grant with issue access"

# Follow apt's installed version, including the bundled references.
export GH_RELEASE=2.108.0
"$helper" gh
assert_contains "$GH_RELEASE" .agents/skills/gh/SKILL.md
assert_contains "$GH_RELEASE" .agents/skills/gh/references/auth.md
echo personal >> .agents/skills/gh/references/auth.md
GH_RELEASE=2.109.0 "$helper" gh > "$work/output" 2>&1
assert_contains 'preserving personal skill' "$work/output"
assert_contains personal .agents/skills/gh/references/auth.md
export RELEASE=1.1.0
for tool in sentry cx hog; do
  "$helper" "$tool"
  .local/bin/"$tool" --version | grep -q '1.1.0' || fail "not updated: $tool"
  OFFLINE=1 "$helper" "$tool" > "$work/output" 2>&1
  assert_contains 'WARN' "$work/output"
  .local/bin/"$tool" --version | grep -q '1.1.0' || fail "lost binary: $tool"
done
assert_contains 1.1.0 .agents/skills/sentry-cli/SKILL.md
assert_contains 1.1.0 .agents/skills/cx-telemetry-querying/SKILL.md
for tool in cx hog; do
  RELEASE=1.0.9 "$helper" "$tool"
  .local/bin/"$tool" --version | grep -q '1.1.0' || fail "downgraded $tool"
done
assert_contains local .agents/skills/integration-mcp/SKILL.md
cmp .cx/profiles/default.toml "$work/profile"
unlink .local/bin/hog-worker
"$helper" hog
[ -x .local/bin/hog-worker ] || fail "broken PostHog install not repaired"

# Expiring a vendor command must give the helper time to remove staging
# files and check that the previous release still works.
SLOW_INSTALL=1 RELEASE=2.0.0 "$helper" cx > "$work/output" 2>&1
assert_contains WARN "$work/output"
[ -s "$work/partial" ] && [ ! -e "$(cat "$work/partial")" ] || fail "installer staging leaked"
.local/bin/cx --version | grep -q 1.1.0 || fail "timed-out upgrade damaged cx"

# Never install over a developer's package-manager symlink.
mv .local/bin/cx "$work/personal-cx"
ln -s "$work/personal-cx" .local/bin/cx
RELEASE=2.0.0 "$helper" cx > "$work/output" 2>&1
assert_contains WARN "$work/output"
[ -L .local/bin/cx ] || fail "replaced personal binary link"
.local/bin/cx --version | grep -q 1.1.0 || fail "updated external binary"
unlink .local/bin/cx
mv "$work/personal-cx" .local/bin/cx

# A colliding executable can print a perfectly valid version. Do not replace
# it, pass it a login command, or attempt to upgrade an orphaned worker.
for tool in sentry cx hog; do
  home="$work/unmanaged-$tool"
  mkdir -p "$home/.local/bin"
  path="$home/.local/bin/$tool"
  printf '#!/bin/sh\ncase "$*" in --version) echo 0.0.1 ;; --help) echo personal ;; *) touch "$FIXTURE/unexpected";; esac\n' > "$path"
  chmod +x "$path"
  HOME="$home" "$helper" "$tool" > "$work/output" 2>&1
  assert_contains WARN "$work/output"
  assert_contains personal "$path"
  if printf '1,2,3\n' | HOME="$home" "$helper" login > "$work/output" 2>&1; then fail "missing tools accepted"; fi
  [ ! -e "$work/unexpected" ] || fail "used unrelated $tool"
done
echo 'personal data' > "$work/unmanaged-cx/.local/bin/cx"
chmod 600 "$work/unmanaged-cx/.local/bin/cx"
HOME="$work/unmanaged-cx" "$helper" cx > "$work/output" 2>&1
assert_contains 'personal data' "$work/unmanaged-cx/.local/bin/cx"
mv "$work/unmanaged-hog/.local/bin/hog" "$work/unmanaged-hog/.local/bin/hog-worker"
HOME="$work/unmanaged-hog" "$helper" hog > "$work/output" 2>&1
assert_contains personal "$work/unmanaged-hog/.local/bin/hog-worker"

# Reject malformed release metadata without executing an installer.
: > "$work/fetches"
RELEASE=dev "$helper" hog > "$work/output" 2>&1
assert_contains WARN "$work/output"
if grep -q 'install.sh' "$work/fetches"; then fail "accepted invalid hog version"; fi

# A damaged or linked config is a personal warning, not a fleet outage.
echo broken > .gemini/config/skills.json
for tool in cx sentry hog; do
  "$helper" "$tool" > "$work/output" 2>&1
  assert_contains 'skills.json' "$work/output"
  assert_contains WARN "$work/output"
done
assert_contains broken .gemini/config/skills.json
mv .gemini/config/skills.json "$work/invalid.json"
echo '{"entries":[]}' > "$work/skills.json"
ln -s "$work/skills.json" .gemini/config/skills.json
"$helper" sentry > "$work/output" 2>&1
assert_contains WARN "$work/output"
[ -L .gemini/config/skills.json ] && grep -qFx '{"entries":[]}' "$work/skills.json" || fail "linked JSON changed"
unlink .gemini/config/skills.json
mv .cx/config.toml "$work/initial.toml"
echo 'bad toml' > .cx/config.toml
"$helper" cx > "$work/output" 2>&1
assert_contains 'config.toml' "$work/output"
assert_contains 'bad toml' .cx/config.toml
mv .cx/config.toml "$work/invalid.toml"
echo '# dotfiles' > "$work/personal.toml"
ln -s "$work/personal.toml" .cx/config.toml
"$helper" cx > "$work/output" 2>&1
assert_contains 'config.toml' "$work/output"
[ -L .cx/config.toml ] && [ "$(cat "$work/personal.toml")" = '# dotfiles' ] || fail "linked TOML changed"
unlink .cx/config.toml
mv "$work/initial.toml" .cx/config.toml

unlink "$work/sentry-auth"
unlink "$work/hog-auth"
if printf '1,3\n' | FAIL_LOGIN=sentry bash "$repo/scripts/devbox-onboard" --integrations; then
  fail "failed login not reported"
fi
[ -e "$work/hog-auth" ] || fail "one login failure blocked the next provider"
[ -f .devbox-onboarded ] || fail "onboarding sentinel lost"

# Simulate a pre-fleet install without any state markers. Adopt the exact
# previous release only. A modified copy must never be taken over.
for tool in sentry cx; do
  name=sentry-cli
  if [ "$tool" = cx ]; then name=cx-telemetry-querying; fi
  home="$work/previous-$tool"
  mkdir -p "$home/.local/bin" "$home/.agents/skills/$name"
  cp ".local/bin/$tool" "$home/.local/bin/"
  cp -r ".agents/skills/$name/." "$home/.agents/skills/$name/"
  cp -r "$home" "$home-edited"
  echo personal >> "$home-edited/.agents/skills/$name/SKILL.md"
  HOME="$home" RELEASE=2.0.0 "$helper" "$tool"
  assert_contains 2.0.0 "$home/.agents/skills/$name/SKILL.md"
  HOME="$home-edited" RELEASE=2.0.0 "$helper" "$tool"
  assert_contains personal "$home-edited/.agents/skills/$name/SKILL.md"
  [ ! -e "$home-edited/.local/share/devbox-integrations/$name" ] || fail "adopted edited $name"
  unlink "$home/.agents/skills/$name/SKILL.md"
  echo custom > "$home/.agents/skills/$name/local.md"
  HOME="$home" RELEASE=2.0.0 "$helper" "$tool"
  assert_contains 2.0.0 "$home/.agents/skills/$name/SKILL.md"
  assert_contains custom "$home/.agents/skills/$name/local.md"
done
echo "PASS: devbox-integrations"
