#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# The dev user in fixtures must be the CURRENT user: a non-root test run can
# only chown/sudo to itself, and CI runners have no 'dev' account.
test_user="$(id -un)"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

make_fake_bin() {
  local fake_bin="$1"

  mkdir -p "$fake_bin"
  cat > "$fake_bin/id" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "-u" ]; then
  echo 0
else
  /usr/bin/id "$@"
fi
EOF
  cat > "$fake_bin/dpkg" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "--print-architecture" ]; then
  echo amd64
elif [ "${1:-}" = "--compare-versions" ]; then
  # Only `gt` is used; sort -V orders these fixtures' versions like dpkg does.
  [ "$3" = gt ] || { echo "fake dpkg: unsupported operator $3" >&2; exit 2; }
  [ "$2" != "$4" ] && [ "$(printf '%s\n%s\n' "$2" "$4" | sort -V | tail -1)" = "$2" ]
else
  exit 0
fi
EOF
  cat > "$fake_bin/dpkg-query" <<'EOF'
#!/usr/bin/env bash
package="${@: -1}"
case "$package" in
  tailscale) echo "$DEVBOX_TAILSCALE_VERSION" ;;
  gh) echo "$DEVBOX_GH_VERSION" ;;
  docker-ce|docker-ce-cli) echo "$DEVBOX_DOCKER_CE_VERSION" ;;
  nodejs) echo "$DEVBOX_SYSTEM_NODE_VERSION" ;;
  google-chrome-stable) echo "$DEVBOX_GOOGLE_CHROME_VERSION" ;;
  git|make|build-essential|jq|unzip|mosh|tmux|htop|ripgrep|fd-find|containerd.io|docker-compose-plugin|libnss3|libgbm1|libasound2t64|fonts-liberation) exit 0 ;;
  tigervnc-standalone-server|tigervnc-tools|openbox) [ "${DEVBOX_TEST_DISPLAY_PACKAGES_INSTALLED:-0}" = 1 ] ;;
  *) exit 1 ;;
esac
EOF
cat > "$fake_bin/apt-get" <<'EOF'
#!/usr/bin/env bash
echo "apt-get $*" >> "$DEVBOX_TEST_LOG"
if [[ "$*" = *"install -y code"* ]] && [ "${DEVBOX_TEST_VSCODE_APT_FAIL:-0}" = 1 ]; then
  exit 47
fi
EOF
  cat > "$fake_bin/install" <<'EOF'
#!/usr/bin/env bash
dest="${@: -1}"
src=""
if [ "$#" -ge 2 ]; then
  src="${@: -2:1}"
fi
if [ "${DEVBOX_TEST_VSCODE_LAUNCHER_INSTALL_FAIL:-0}" = 1 ] \
    && [ -n "${VSCODE_LAUNCHER:-}" ] \
    && [ "$dest" = "$VSCODE_LAUNCHER" ]; then
  echo "install $src $dest" >> "$DEVBOX_TEST_VSCODE_INSTALL_LOG"
  exit 64
fi
if [ -n "${DEVBOX_TEST_PASEO_LAUNCHER_INSTALL_LOG:-}" ] \
    && { [ "$dest" = "${PASEO_BIN:-}" ] || [ "$dest" = "${PASEO_SYSTEM_BIN:-}" ]; }; then
  echo "install $*" >> "$DEVBOX_TEST_PASEO_LAUNCHER_INSTALL_LOG"
fi
/usr/bin/install "$@"
EOF
  cat > "$fake_bin/apt-cache" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = policy ] && [ "${2:-}" = code ]; then
  printf 'Candidate: 1.99.0\n'
fi
EOF
  cat > "$fake_bin/curl" <<'EOF'
#!/usr/bin/env bash
out=""
url=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o)
      out="$2"
      shift 2
      ;;
    -*)
      shift
      ;;
    *)
      url="$1"
      shift
      ;;
  esac
done
[ -n "$out" ] || exit 2
if [ -n "${DEVBOX_TEST_PASEO_TARBALL_SOURCE:-}" ] \
    && [[ "$url" == *"registry.npmjs.org/@getpaseo/cli"* ]]; then
  echo "download $url $out" >> "$DEVBOX_TEST_PASEO_DOWNLOAD_LOG"
  if [ "${DEVBOX_TEST_PASEO_DOWNLOAD_FAIL:-0}" = 1 ]; then
    exit 44
  fi
  cp "$DEVBOX_TEST_PASEO_TARBALL_SOURCE" "$out"
elif [ -n "${DEVBOX_TEST_CODEX_INSTALLER_SOURCE:-}" ]; then
  echo "download $out" >> "$DEVBOX_TEST_CODEX_DOWNLOAD_LOG"
  if [ "${DEVBOX_TEST_CODEX_DOWNLOAD_FAIL:-0}" = 1 ]; then
    exit 44
  fi
  cp "$DEVBOX_TEST_CODEX_INSTALLER_SOURCE" "$out"
else
  printf 'fake key\n' > "$out"
fi
EOF
  cat > "$fake_bin/gpg" <<'EOF'
#!/usr/bin/env bash
out=""
in=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o)
      out="$2"
      shift 2
      ;;
    --batch|--yes|--dearmor)
      shift
      ;;
    *)
      in="$1"
      shift
      ;;
  esac
done
cp "$in" "$out"
EOF
  cat > "$fake_bin/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "systemctl $*" >> "$DEVBOX_TEST_LOG"
if [ "$*" = "daemon-reload" ] && [ "${DEVBOX_TEST_DAEMON_RELOAD_FAIL:-0}" = 1 ]; then
  exit 58
fi
case "$*" in
  "daemon-reload")
    if [ -f "${PASEO_DAEMON_SERVICE_FILE:-}" ]; then
      cp "$PASEO_DAEMON_SERVICE_FILE" "$PASEO_DAEMON_SERVICE_FILE.loaded"
    fi
    ;;
  "show paseo.service -p LoadState --value")
    [ "${DEVBOX_TEST_SERVICE_QUERY_FAIL:-}" != LoadState ] || exit 59
    if [ -f "$PASEO_DAEMON_SERVICE_FILE.loaded" ]; then echo loaded; else echo not-found; fi
    ;;
  "show paseo.service -p NeedDaemonReload --value")
    [ "${DEVBOX_TEST_SERVICE_QUERY_FAIL:-}" != NeedDaemonReload ] || exit 59
    if cmp -s "$PASEO_DAEMON_SERVICE_FILE" "$PASEO_DAEMON_SERVICE_FILE.loaded"; then echo no; else echo yes; fi
    ;;
  "is-enabled --quiet paseo.service"|"is-active --quiet paseo.service")
    [ -f "$PASEO_DAEMON_SERVICE_FILE.enabled" ]
    ;;
  "enable --now paseo.service")
    touch "$PASEO_DAEMON_SERVICE_FILE.enabled"
    ;;
  "show -p NeedDaemonReload --value devbox-vnc.service devbox-openbox.service chrome-steered.service")
    printf '%s\n' "${DEVBOX_TEST_DISPLAY_NEEDS_RELOAD:-no}"
    ;;
  "is-enabled --quiet devbox-vnc.service"|"is-active --quiet devbox-vnc.service"|"is-enabled --quiet devbox-openbox.service"|"is-active --quiet devbox-openbox.service")
    [ -f "$DEVBOX_TEST_LOG.display-enabled" ]
    ;;
  "enable --now devbox-vnc.service devbox-openbox.service")
    touch "$DEVBOX_TEST_LOG.display-enabled"
    ;;
  "show chrome-steered.service -p MainPID --value")
    printf '%s\n' "${DEVBOX_TEST_CHROME_STEERED_PID:-0}"
    ;;
  "restart chrome-steered.service")
    # The restarted Chrome runs the loaded (drop-in) command line.
    printf '%s\0' /usr/bin/google-chrome-stable --remote-debugging-port=9222 \
      > "$DEVBOX_TEST_PROC_ROOT/$DEVBOX_TEST_CHROME_STEERED_PID/cmdline"
    ;;
esac
EOF
  cat > "$fake_bin/mountpoint" <<'EOF'
#!/usr/bin/env bash
path="${@: -1}"
case "$path" in
  "$DEVBOX_DATA_MOUNT") exit 0 ;;
  "$DEVBOX_CONTAINERD_STATE_DIR") exit "${DEVBOX_TEST_CONTAINERD_MOUNTED_RC:-0}" ;;
  *) exit 1 ;;
esac
EOF
  cat > "$fake_bin/mount" <<'EOF'
#!/usr/bin/env bash
echo "mount $*" >> "$DEVBOX_TEST_LOG"
EOF
  cat > "$fake_bin/chown" <<'EOF'
#!/usr/bin/env bash
# Tripwire log: the sudo fake rejects any run whose installer was chowned to
# the dev user, so a reintroduced ownership transfer fails loudly.
if [ -n "${DEVBOX_TEST_CODEX_CHOWN_LOG:-}" ] && [ "${1:-}" = "${DEV_USER:-}" ]; then
  echo "chown $*" >> "$DEVBOX_TEST_CODEX_CHOWN_LOG"
else
  echo "chown $*" >> "$DEVBOX_TEST_LOG"
fi
EOF
  cat > "$fake_bin/chmod" <<'EOF'
#!/usr/bin/env bash
if [ -n "${DEVBOX_TEST_CODEX_CHMOD_LOG:-}" ] && [ "${1:-}" = 0644 ]; then
  echo "chmod $*" >> "$DEVBOX_TEST_CODEX_CHMOD_LOG"
  if [ "${DEVBOX_TEST_CODEX_CHMOD_FAIL:-0}" = 1 ]; then
    exit 43
  fi
fi
/usr/bin/chmod "$@"
EOF
  cat > "$fake_bin/mv" <<'EOF'
#!/usr/bin/env bash
if [ -n "${DEVBOX_TEST_CODEX_STATE_LOG:-}" ]; then
  echo "mv $*" >> "$DEVBOX_TEST_CODEX_STATE_LOG"
  if [ "${DEVBOX_TEST_CODEX_STATE_MOVE_FAIL:-0}" = 1 ]; then
    exit 46
  fi
fi
if [ -n "${DEVBOX_TEST_PASEO_STATE_LOG:-}" ] \
    && [ "$#" -eq 3 ] \
    && [ "$1" = -f ] \
    && [ "$2" = "$PASEO_REQUIRED_FILE" ] \
    && [ "$3" = "$PASEO_SUCCESS_FILE" ]; then
  echo "mv $*" >> "$DEVBOX_TEST_PASEO_STATE_LOG"
  if [ "${DEVBOX_TEST_PASEO_STATE_MOVE_FAIL:-0}" = 1 ]; then
    exit 56
  fi
fi
/usr/bin/mv "$@"
EOF
  cat > "$fake_bin/usermod" <<'EOF'
#!/usr/bin/env bash
echo "usermod $*" >> "$DEVBOX_TEST_LOG"
EOF
  cat > "$fake_bin/sudo" <<'EOF'
#!/usr/bin/env bash
if [ "${DEVBOX_TEST_VSCODE_SUDO_FAIL:-0}" = 1 ]; then
  echo "unexpected sudo $*" >&2
  exit 48
fi
case "$*" in
  *"nvm --version"*)
    echo "$DEVBOX_NVM_VERSION"
    ;;
  *"nvm install"*|*"nvm alias default"*)
    echo "sudo $*" >> "$DEVBOX_TEST_LOG"
    ;;
  *"timeout -k 30 300 ${CODEX_BIN:-/__unset_codex__} update"*)
    # Must precede the installer branch below: the update carries the same
    # CODEX_NON_INTERACTIVE=1 that the installer branch matches on.
    if [ "$#" -ne 12 ] \
        || [ "$1" != -u ] \
        || [ "$2" != "$DEV_USER" ] \
        || [ "$3" != -H ] \
        || [ "$4" != env ] \
        || [ "$5" != "HOME=$DEV_HOME" ] \
        || [ "$6" != CODEX_NON_INTERACTIVE=1 ] \
        || [ "$7" != timeout ] \
        || [ "$8" != -k ] \
        || [ "$9" != 30 ] \
        || [ "${10}" != 300 ] \
        || [ "${11}" != "$CODEX_BIN" ] \
        || [ "${12}" != update ]; then
      echo "Codex update did not use the expected dev-user boundary: $*" >&2
      exit 1
    fi
    if [ "$PWD" != "$DEV_HOME" ]; then
      echo "Codex update did not start from the dev home: cwd=$PWD expected=$DEV_HOME" >&2
      exit 1
    fi
    # Logged here as well as in the stub, so "the updater never ran" is
    # provable for a box whose codex stub cannot log at all.
    echo "boundary $*" >> "${DEVBOX_TEST_CODEX_UPDATE_LOG:-/dev/null}"
    shift 3
    "$@"
    ;;
  *"CODEX_NON_INTERACTIVE=1"*)
    installer="${@: -1}"
    # The verified script must stay owned by the converge user (root in
    # production): a chown to $DEV_USER would hand the dev write access
    # between verification and execution.
    if [ -f "$DEVBOX_TEST_CODEX_CHOWN_LOG" ] \
        && grep -q "^chown $DEV_USER " "$DEVBOX_TEST_CODEX_CHOWN_LOG"; then
      echo "Codex installer ownership was transferred to the dev user: $installer" >&2
      exit 1
    fi
    if [ "$(stat -c '%a' "$installer")" != 644 ]; then
      echo "Codex installer is not read-only for dev (0644): $installer" >&2
      exit 1
    fi
    while [ "$#" -gt 0 ]; do
      case "$1" in
        -u) shift 2 ;;
        -H) shift ;;
        *) break ;;
      esac
    done
    "$@"
    ;;
  *"${CODEX_BIN:-/__unset_codex__} --version"*)
    if [ "$#" -ne 7 ] \
        || [ "$1" != -u ] \
        || [ "$2" != "$DEV_USER" ] \
        || [ "$3" != -H ] \
        || [ "$4" != env ] \
        || [ "$5" != "HOME=$DEV_HOME" ] \
        || [ "$6" != "$CODEX_BIN" ] \
        || [ "$7" != --version ]; then
      echo "Codex verification did not use the expected dev-user boundary: $*" >&2
      exit 1
    fi
    echo "verify $*" >> "$DEVBOX_TEST_CODEX_VERIFY_LOG"
    if [ "${DEVBOX_TEST_CODEX_VERIFY_FAIL:-0}" = 1 ]; then
      exit 45
    fi
    "$6" "$7"
    ;;
  *"${NPM_BIN:-/__unset_npm__} install -g "*"/paseo-cli.tgz"*)
    if [ "$#" -ne 10 ] \
        || [ "$1" != -u ] \
        || [ "$2" != "$DEV_USER" ] \
        || [ "$3" != -H ] \
        || [ "$4" != env ] \
        || [ "$5" != "HOME=$DEV_HOME" ] \
        || [ "$6" != "NPM_CONFIG_PREFIX=$PASEO_NPM_PREFIX" ] \
        || [ "$7" != "$NPM_BIN" ] \
        || [ "$8" != install ] \
        || [ "$9" != -g ]; then
      echo "Paseo install did not use the expected dev-user prefix boundary: $*" >&2
      exit 1
    fi
    case "${10}" in
      */paseo-cli.tgz) ;;
      *)
        echo "Paseo install target is not the verified local tarball: ${10}" >&2
        exit 1
        ;;
    esac
    echo "install $*" >> "$DEVBOX_TEST_PASEO_INSTALL_BOUNDARY_LOG"
    shift 3
    "$@"
    ;;
  *"${VSCODE_BIN:-/__unset_vscode__} --version"*)
    if [ "$#" -ne 7 ] \
        || [ "$1" != -u ] \
        || [ "$2" != "$DEV_USER" ] \
        || [ "$3" != -H ] \
        || [ "$4" != env ] \
        || [ "$5" != "HOME=$DEV_HOME" ] \
        || [ "$6" != "$VSCODE_BIN" ] \
        || [ "$7" != --version ]; then
      echo "VS Code version verification did not use the expected dev-user boundary: $*" >&2
      exit 1
    fi
    echo "verify $*" >> "$DEVBOX_TEST_VSCODE_VERIFY_LOG"
    "$6" "$7"
    ;;
  *"${VSCODE_BIN:-/__unset_vscode__} serve-web --help"*)
    if [ "$#" -ne 8 ] \
        || [ "$1" != -u ] \
        || [ "$2" != "$DEV_USER" ] \
        || [ "$3" != -H ] \
        || [ "$4" != env ] \
        || [ "$5" != "HOME=$DEV_HOME" ] \
        || [ "$6" != "$VSCODE_BIN" ] \
        || [ "$7" != serve-web ] \
        || [ "$8" != --help ]; then
      echo "VS Code serve-web verification did not use the expected dev-user boundary: $*" >&2
      exit 1
    fi
    echo "verify $*" >> "$DEVBOX_TEST_VSCODE_VERIFY_LOG"
    "$6" "$7" "$8"
    ;;
  *"${PASEO_BIN:-/__unset_paseo__} --version"*)
    if [ "$#" -ne 8 ] \
        || [ "$1" != -u ] \
        || [ "$2" != "$DEV_USER" ] \
        || [ "$3" != -H ] \
        || [ "$4" != env ] \
        || [ "$5" != "HOME=$DEV_HOME" ] \
        || [ "$6" != "NPM_CONFIG_PREFIX=$PASEO_NPM_PREFIX" ] \
        || [ "$7" != "$PASEO_BIN" ] \
        || [ "$8" != --version ]; then
      echo "Paseo verification did not use the expected dev-user boundary: $*" >&2
      exit 1
    fi
    echo "verify $*" >> "$DEVBOX_TEST_PASEO_VERIFY_LOG"
    if [ "${DEVBOX_TEST_PASEO_VERIFY_FAIL:-0}" = 1 ]; then
      exit 52
    fi
    shift 3
    "$@"
    ;;
  *"${CODEX_BIN:-/__unset_codex__} login status"*)
    if [ "$#" -ne 8 ] \
        || [ "$1" != -u ] \
        || [ "$2" != "$DEV_USER" ] \
        || [ "$3" != -H ] \
        || [ "$4" != env ] \
        || [ "$5" != "HOME=$DEV_HOME" ] \
        || [ "$6" != "$CODEX_BIN" ] \
        || [ "$7" != login ] \
        || [ "$8" != status ]; then
      echo "Codex login check did not use the expected dev-user boundary: $*" >&2
      exit 1
    fi
    if [ "$PWD" != "$DEV_HOME" ]; then
      echo "Codex login check did not start from the dev home: cwd=$PWD expected=$DEV_HOME" >&2
      exit 1
    fi
    shift 5
    "$@"
    ;;
  *" plugin "*)
    if [ "$#" -lt 7 ] \
        || [ "$1" != -u ] \
        || [ "$2" != "$DEV_USER" ] \
        || [ "$3" != -H ] \
        || [ "$4" != env ] \
        || [ "$5" != "HOME=$DEV_HOME" ]; then
      echo "Plugin command did not use the expected dev-user boundary: $*" >&2
      exit 1
    fi
    if [ "$PWD" != "$DEV_HOME" ]; then
      echo "Plugin command did not start from the dev home: cwd=$PWD expected=$DEV_HOME" >&2
      exit 1
    fi
    shift 5
    "$@"
    ;;
  *"${TMUX_BIN:-/__unset_tmux__} source-file"*)
    if [ "$#" -ne 6 ] \
        || [ "$1" != -u ] \
        || [ "$2" != "$DEV_USER" ] \
        || [ "$3" != -H ] \
        || [ "$4" != "$TMUX_BIN" ] \
        || [ "$5" != source-file ] \
        || [ "$6" != "$TMUX_CONF_FILE" ]; then
      echo "tmux reload did not use the expected dev-user boundary: $*" >&2
      exit 1
    fi
    if [ "$PWD" != "$DEV_HOME" ]; then
      echo "tmux reload did not start from the dev home: cwd=$PWD expected=$DEV_HOME" >&2
      exit 1
    fi
    echo "reload $*" >> "$DEVBOX_TEST_TMUX_RELOAD_LOG"
    shift 3
    "$@"
    ;;
  *"timeout -k 30 300 ${CLAUDE_BIN:-/__unset_claude__} update"*)
    if [ "$#" -ne 11 ] \
        || [ "$1" != -u ] \
        || [ "$2" != "$DEV_USER" ] \
        || [ "$3" != -H ] \
        || [ "$4" != env ] \
        || [ "$5" != "HOME=$DEV_HOME" ] \
        || [ "$6" != timeout ] \
        || [ "$7" != -k ] \
        || [ "$8" != 30 ] \
        || [ "$9" != 300 ] \
        || [ "${10}" != "$CLAUDE_BIN" ] \
        || [ "${11}" != update ]; then
      echo "Claude update did not use the expected dev-user boundary: $*" >&2
      exit 1
    fi
    if [ "$PWD" != "$DEV_HOME" ]; then
      echo "Claude update did not start from the dev home: cwd=$PWD expected=$DEV_HOME" >&2
      exit 1
    fi
    # Logged here as well as in the stub, so "the updater never ran" is
    # provable for a box whose claude stub cannot log at all.
    echo "boundary $*" >> "${DEVBOX_TEST_CLAUDE_UPDATE_LOG:-/dev/null}"
    shift 3
    "$@"
    ;;
  *"${CLAUDE_BIN:-/__unset_claude__} --version"*)
    if [ "$#" -ne 7 ] \
        || [ "$1" != -u ] \
        || [ "$2" != "$DEV_USER" ] \
        || [ "$3" != -H ] \
        || [ "$4" != env ] \
        || [ "$5" != "HOME=$DEV_HOME" ] \
        || [ "$6" != "$CLAUDE_BIN" ] \
        || [ "$7" != --version ]; then
      echo "Claude verification did not use the expected dev-user boundary: $*" >&2
      exit 1
    fi
    "$6" "$7"
    ;;
  *"HOME=$DEV_HOME bash "*" latest")
    if [ "$#" -ne 8 ] \
        || [ "$1" != -u ] \
        || [ "$2" != "$DEV_USER" ] \
        || [ "$3" != -H ] \
        || [ "$4" != env ] \
        || [ "$5" != "HOME=$DEV_HOME" ] \
        || [ "$6" != bash ] \
        || [ "$8" != latest ]; then
      echo "Claude installer did not use the expected dev-user boundary: $*" >&2
      exit 1
    fi
    # Same rule as the Codex branch: the verified script must stay owned by
    # the converge user and read-only for dev through execution.
    if [ -f "${DEVBOX_TEST_LOG:-}" ] && grep -q "^chown $DEV_USER " "$DEVBOX_TEST_LOG"; then
      echo "Claude installer ownership was transferred to the dev user: $7" >&2
      exit 1
    fi
    if [ "$(stat -c '%a' "$7")" != 644 ]; then
      echo "Claude installer is not read-only for dev (0644): $7" >&2
      exit 1
    fi
    if [ "$PWD" != "$DEV_HOME" ]; then
      echo "Claude installer did not start from the dev home: cwd=$PWD expected=$DEV_HOME" >&2
      exit 1
    fi
    shift 5
    HOME="$DEV_HOME" "$@"
    ;;
  "-u $DEV_USER -H env HOME=$DEV_HOME $DEVBOX_INSTALL_DIR/devbox-integrations "*)
    [ "$PWD" = "$DEV_HOME" ] || exit 1
    echo "integration ${!#}" >> "$DEVBOX_TEST_LOG"
    ;;
  *"timeout -k 30 300 ${AGY_BIN:-/__unset_agy__} update"*)
    echo "agy update" >> "${DEVBOX_TEST_AGY_LOG:-/dev/null}"
    if [ "${DEVBOX_TEST_AGY_UPDATE_FAIL:-0}" = 1 ]; then
      exit 47
    fi
    if [ -n "${DEVBOX_TEST_AGY_VERSION_STATE:-}" ]; then
      printf '1.5.28\n' > "$DEVBOX_TEST_AGY_VERSION_STATE"
    fi
    ;;
  *"${AGY_BIN:-/__unset_agy__} --version"*)
    [ -x "$AGY_BIN" ] || exit 127
    cat "${DEVBOX_TEST_AGY_VERSION_STATE:-/dev/null}"
    ;;
  *"HOME=$DEV_HOME bash "*)
    # Antigravity installer: run by dev from the dev home, while root keeps
    # ownership and dev only gets read access (0644).
    if [ "$PWD" != "$DEV_HOME" ]; then
      echo "agy installer did not start from the dev home: cwd=$PWD" >&2
      exit 1
    fi
    if [ "$(stat -c '%a' "${!#}")" != 644 ]; then
      echo "agy installer is not 0644: ${!#}" >&2
      exit 1
    fi
    shift 3
    "$@"
    ;;
  *"${PASEO_BIN:-/__unset_paseo__} reload --json"*)
    echo "paseo reload" >> "${DEVBOX_TEST_PASEO_RELOAD_LOG:-/dev/null}"
    [ "${DEVBOX_TEST_PASEO_RELOAD_FAIL:-0}" != 1 ]
    ;;
  *"-H rm -rf "*)
    # Root must never unlink anything under the dev home: pruning superseded
    # Codex releases and retiring dropped tools both go through the dev user.
    if [ "$#" -ne 6 ] \
        || [ "$1" != -u ] \
        || [ "$2" != "$DEV_USER" ] \
        || [ "$3" != -H ] \
        || [ "$4" != rm ] \
        || [ "$5" != -rf ]; then
      echo "dev-home removal did not use the expected dev-user boundary: $*" >&2
      exit 1
    fi
    echo "prune $6" >> "${DEVBOX_TEST_CODEX_PRUNE_LOG:-/dev/null}"
    shift 3
    "$@"
    ;;
  *)
    echo "unexpected sudo $*" >&2
    exit 1
    ;;
esac
EOF
  cat > "$fake_bin/node" <<'EOF'
#!/usr/bin/env bash
case "${2:-}" in
  *"chrome-devtools-mcp"*)
    echo "$DEVBOX_CHROME_DEVTOOLS_MCP_VERSION"
    ;;
  *)
    exit 1
    ;;
esac
EOF
  cat > "$fake_bin/npm" <<'EOF'
#!/usr/bin/env bash
echo "npm $*" >> "$DEVBOX_TEST_LOG"
case "$*" in "install -g "*"/paseo-cli.tgz")
  if [ ! -f "$3" ]; then
    echo "Paseo npm install target tarball is missing: $3" >&2
    exit 59
  fi
  if [ "${NPM_CONFIG_PREFIX:-}" != "$PASEO_NPM_PREFIX" ]; then
    echo "Paseo npm install used prefix '${NPM_CONFIG_PREFIX:-unset}', expected '$PASEO_NPM_PREFIX'" >&2
    exit 57
  fi
  if [ "${DEVBOX_TEST_PASEO_INSTALL_FAIL:-0}" = 1 ]; then
    exit 51
  fi
  mkdir -p "$(dirname "$PASEO_USER_BIN")" "$PASEO_PACKAGE_DIR"
  cat > "$PASEO_USER_BIN" <<'PASEO_EOF'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then
  printf '0.1.107\n'
  exit 0
fi
printf 'prefix=%s paseo %s\n' "${NPM_CONFIG_PREFIX:-unset}" "$*" >> "$DEVBOX_TEST_PASEO_RUNTIME_LOG"
exit 53
PASEO_EOF
  chmod 0755 "$PASEO_USER_BIN"
  /usr/bin/chown -R "$DEV_USER:$DEV_USER" "$PASEO_NPM_PREFIX"
esac
EOF
  cat > "$fake_bin/aws" <<'EOF'
#!/usr/bin/env bash
echo "aws-cli/$DEVBOX_AWS_CLI_VERSION Python/3.12.0 Linux/6 exe/x86_64.ubuntu.24"
EOF
  cat > "$fake_bin/claude" <<'EOF'
#!/usr/bin/env bash
command="claude $*"
echo "$command" >> "$DEVBOX_TEST_PLUGIN_LOG"
[ "${DEVBOX_TEST_PLUGIN_FAIL_COMMAND:-}" != "$command" ]
EOF
cat > "$fake_bin/codex" <<'EOF'
#!/usr/bin/env bash
command="codex $*"
echo "$command" >> "$DEVBOX_TEST_PLUGIN_LOG"
[ "$command" != "codex login status" ] || [ "${DEVBOX_TEST_CODEX_NOT_LOGGED_IN:-0}" != 1 ] || exit 1
[ "${DEVBOX_TEST_PLUGIN_FAIL_COMMAND:-}" != "$command" ]
EOF
  cat > "$fake_bin/tailscale" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  "ip -4")
    echo "tailscale $*" >> "$DEVBOX_TEST_PASEO_TAILSCALE_LOG"
    [ "${DEVBOX_TEST_PASEO_TAILSCALE_IP_FAIL:-0}" != 1 ] || exit 54
    printf '%s\n' "${DEVBOX_TEST_PASEO_TAILSCALE_IP:-100.64.10.20}"
    ;;
  "status --json")
    echo "tailscale $*" >> "$DEVBOX_TEST_PASEO_TAILSCALE_LOG"
    [ "${DEVBOX_TEST_PASEO_TAILSCALE_STATUS_FAIL:-0}" != 1 ] || exit 55
    printf '{"Self":{"DNSName":"%s"}}\n' \
      "${DEVBOX_TEST_PASEO_TAILSCALE_DNS:-alice-devbox.example-tailnet.ts.net.}"
    ;;
  "serve --yes --bg 8000")
    echo "tailscale $*" >> "$DEVBOX_TEST_VSCODE_LAUNCH_LOG"
    [ "${DEVBOX_TEST_TAILSCALE_SERVE_FAIL:-0}" != 1 ] || exit 47
    ;;
  "serve status --json")
    if [ -f "$DEVBOX_TEST_LOG.serve-5901" ]; then
      printf '{"TCP":{"5901":{"TCPForward":"127.0.0.1:5901"}}}\n'
    else
      printf '{}\n'
    fi
    ;;
  "serve --yes --bg --tcp=5901 tcp://127.0.0.1:5901")
    echo "tailscale $*" >> "$DEVBOX_TEST_LOG"
    touch "$DEVBOX_TEST_LOG.serve-5901"
    ;;
  *)
    echo "unexpected tailscale $*" >&2
    exit 49
    ;;
esac
EOF
  cat > "$fake_bin/code" <<'EOF'
#!/usr/bin/env bash
echo "code $*" >> "$DEVBOX_TEST_VSCODE_LOG"
case "${1:-}" in
  --version) printf '1.99.0\n' ;;
  serve-web)
    if [ "${2:-}" = --help ]; then
      printf 'serve-web help\n'
    elif [ "${2:-}" = --host ]; then
      :
    else
      exit 2
    fi
    ;;
  *) exit 2 ;;
esac
EOF
  cat > "$fake_bin/git" <<'EOF'
#!/usr/bin/env bash
if [ -n "${DEVBOX_TEST_GIT_LOG:-}" ]; then
  echo "git $*" >> "$DEVBOX_TEST_GIT_LOG"
fi
dir=""
if [ "${1:-}" = -C ]; then
  dir="$2"
  shift 2
fi
case "${1:-}" in
  init)
    mkdir -p "${@: -1}/.git"
    ;;
  remote)
    ;;
  fetch)
    if [ "${DEVBOX_TEST_GIT_FETCH_FAIL:-0}" = 1 ]; then
      exit 128
    fi
    ;;
  checkout)
    printf '%s\n' "${@: -1}" > "$dir/.git/FAKE_HEAD"
    ;;
  rev-parse)
    cat "$dir/.git/FAKE_HEAD" 2>/dev/null || exit 128
    ;;
  *)
    echo "unexpected git $*" >&2
    exit 1
    ;;
esac
EOF
  cat > "$fake_bin/tmux" <<'EOF'
#!/usr/bin/env bash
if [ -n "${DEVBOX_TEST_TMUX_LOG:-}" ]; then
  echo "tmux $*" >> "$DEVBOX_TEST_TMUX_LOG"
fi
exit 0
EOF
  chmod 0755 "$fake_bin"/*
}

extract_codex_step() {
  local out="$1"
  {
    sed -n '/^codex_record_success()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
    sed -n '/^release_in_use()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
    sed -n '/^prune_codex_releases()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
    sed -n '/^ensure_codex_cli()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
  } > "$out"
  grep -q '^codex_record_success()' "$out" || fail "could not extract codex_record_success"
  grep -q '^release_in_use()' "$out" || fail "could not extract release_in_use"
  grep -q '^prune_codex_releases()' "$out" || fail "could not extract prune_codex_releases"
  grep -q '^ensure_codex_cli()' "$out" || fail "could not extract ensure_codex_cli"
  grep -q '^}' "$out" || fail "extracted ensure_codex_cli is truncated"
}

extract_paseo_step() {
  local out="$1"
  {
    sed -n '/^ensure_paseo_daemon()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
    sed -n '/^ensure_paseo()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
  } > "$out"
  grep -q '^ensure_paseo()' "$out" || fail "could not extract ensure_paseo"
  grep -q '^}' "$out" || fail "extracted ensure_paseo is truncated"
}

extract_agent_plugins_step() {
  local out="$1"
  sed -n '/^ensure_agent_plugins()/,/^}/p' "$repo_root/scripts/devbox-toolchain" > "$out"
  grep -q '^ensure_agent_plugins()' "$out" || fail "could not extract ensure_agent_plugins"
  grep -q '^}' "$out" || fail "extracted ensure_agent_plugins is truncated"
}

extract_tmux_plugins_step() {
  local out="$1"
  {
    sed -n '/^tmux_plugins_block()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
    sed -n '/^ensure_tmux_plugin_repo()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
    sed -n '/^ensure_tmux_conf_block()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
    sed -n '/^tmux_live_source()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
    sed -n '/^ensure_tmux_plugins()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
  } > "$out"
  grep -q '^ensure_tmux_plugins()' "$out" || fail "could not extract ensure_tmux_plugins"
}

extract_vscode_step() {
  local out="$1"

  {
    printf '%s\n' 'APT_GET=(apt-get -o DPkg::Lock::Timeout=300)'
    printf '%s\n' 'apt_updated=false'
    printf '%s\n' 'apt_needs_update=false'
    sed -n '/^install_if_changed()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
    sed -n '/^install_apt_file_if_changed()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
    sed -n '/^write_apt_source()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
    sed -n '/^download_dearmored_keyring()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
    sed -n '/^apt_update_if_needed()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
    sed -n '/^dpkg_version()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
    sed -n '/^ensure_apt_package_version()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
    sed -n '/^install_vscode_launcher()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
    sed -n '/^ensure_vscode()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
  } > "$out"

  grep -q '^ensure_vscode()' "$out" || fail "could not extract ensure_vscode"
}

make_fake_codex_installer() {
  local out="$1"
  cat > "$out" <<'EOF'
#!/bin/sh
set -eu
printf 'install non_interactive=%s release=%s dir=%s home=%s\n' \
  "${CODEX_NON_INTERACTIVE:-unset}" "${CODEX_RELEASE:-unset}" \
  "${CODEX_INSTALL_DIR:-unset}" "${HOME:-unset}" >> "$DEVBOX_TEST_LOG"
if [ "${DEVBOX_TEST_CODEX_INSTALL_FAIL:-0}" = 1 ]; then
  exit 42
fi
mkdir -p "$CODEX_INSTALL_DIR"
cat > "$CODEX_INSTALL_DIR/codex" <<'CODEX_EOF'
#!/bin/sh
# `update` records who ran it (the boundary the converge must keep) and then
# switches what --version reports, so a test can tell the pre-update reading
# apart from the post-update one.
state="${DEVBOX_TEST_CODEX_STUB_STATE:-/dev/null}"
case "${1:-}" in
  update)
    printf 'update user=%s home=%s cwd=%s non_interactive=%s\n' \
      "$(id -un)" "${HOME:-unset}" "$PWD" "${CODEX_NON_INTERACTIVE:-unset}" \
      >> "${DEVBOX_TEST_CODEX_UPDATE_LOG:-/dev/null}"
    if [ "${DEVBOX_TEST_CODEX_UPDATE_FAIL:-0}" = 1 ]; then
      echo "codex: update failed" >&2
      exit 1
    fi
    if [ -n "${DEVBOX_TEST_CODEX_UPDATED_VERSION:-}" ]; then
      printf '%s\n' "$DEVBOX_TEST_CODEX_UPDATED_VERSION" > "$state"
    fi
    printf 'Update ran successfully! Please restart Codex.\n'
    ;;
  *)
    if [ -s "$state" ]; then
      cat "$state"
    else
      printf 'codex-cli test\n'
    fi
    ;;
esac
CODEX_EOF
chmod 0755 "$CODEX_INSTALL_DIR/codex"
EOF
}

run_codex_step() {
  local workdir="$1"
  local function_file="$workdir/ensure-codex.sh"

  extract_codex_step "$function_file"
  DEVBOX_TEST_LOG="$workdir/install.log" \
    DEVBOX_TEST_CODEX_CHOWN_LOG="$workdir/chown.log" \
    DEVBOX_TEST_CODEX_CHMOD_LOG="$workdir/chmod.log" \
    DEVBOX_TEST_CODEX_CHMOD_FAIL="${DEVBOX_TEST_CODEX_CHMOD_FAIL:-0}" \
    DEVBOX_TEST_CODEX_DOWNLOAD_LOG="$workdir/download.log" \
    DEVBOX_TEST_CODEX_DOWNLOAD_FAIL="${DEVBOX_TEST_CODEX_DOWNLOAD_FAIL:-0}" \
    DEVBOX_TEST_CODEX_INSTALLER_SOURCE="$workdir/install.sh" \
    DEVBOX_TEST_CODEX_INSTALL_FAIL="${DEVBOX_TEST_CODEX_INSTALL_FAIL:-0}" \
    DEVBOX_TEST_CODEX_STATE_LOG="$workdir/state.log" \
    DEVBOX_TEST_CODEX_STATE_MOVE_FAIL="${DEVBOX_TEST_CODEX_STATE_MOVE_FAIL:-0}" \
    DEVBOX_TEST_CODEX_VERIFY_LOG="$workdir/verify.log" \
    DEVBOX_TEST_CODEX_VERIFY_FAIL="${DEVBOX_TEST_CODEX_VERIFY_FAIL:-0}" \
    DEVBOX_TEST_CODEX_UPDATE_LOG="$workdir/update.log" \
    DEVBOX_TEST_CODEX_UPDATE_FAIL="${DEVBOX_TEST_CODEX_UPDATE_FAIL:-0}" \
    DEVBOX_TEST_CODEX_UPDATED_VERSION="${DEVBOX_TEST_CODEX_UPDATED_VERSION:-}" \
    DEVBOX_TEST_CODEX_STUB_STATE="$workdir/codex-stub-version" \
    DEVBOX_TEST_CODEX_PRUNE_LOG="$workdir/prune.log" \
    CODEX_STANDALONE_DIR="$workdir/home/.codex/packages/standalone" \
    PROC_ROOT="$workdir/proc" \
    DEV_USER="$test_user" \
    DEV_HOME="$workdir/home" \
    GCP_RUNTIME_BUCKET_FILE="$workdir/etc/devbox/runtime-bucket" \
    BOOTSTRAP_COMPLETE_FILE="$workdir/var/lib/devbox-bootstrap/complete" \
    CODEX_REQUIRED_FILE="$workdir/var/lib/devbox-runtime/codex-cli-required" \
    CODEX_SUCCESS_FILE="$workdir/var/lib/devbox-runtime/codex-cli-installed" \
    CODEX_INSTALLER_URL=https://chatgpt.com/codex/install.sh \
    CODEX_INSTALL_DIR="$workdir/home/.local/bin" \
    CODEX_BIN="$workdir/home/.local/bin/codex" \
    PATH="$workdir/fake-bin:$PATH" \
    bash -c 'set -euo pipefail; source "$1"; ensure_codex_cli' _ "$function_file"
}

run_paseo_step() {
  local workdir="$1"
  local function_file="$workdir/ensure-paseo.sh"

  extract_paseo_step "$function_file"
  # Fixture registry tarball; the sha pin defaults to its real sha and the
  # version pin matches the fake npm's installed paseo. Tests override either
  # env to exercise the mismatch paths.
  printf 'fake @getpaseo/cli tarball\n' > "$workdir/paseo-cli.tgz"
  DEVBOX_PASEO_CLI_VERSION="${DEVBOX_PASEO_CLI_VERSION:-0.1.107}" \
    DEVBOX_PASEO_CLI_TARBALL_SHA256="${DEVBOX_PASEO_CLI_TARBALL_SHA256:-$(sha256sum "$workdir/paseo-cli.tgz" | cut -d' ' -f1)}" \
    DEVBOX_TEST_PASEO_TARBALL_SOURCE="$workdir/paseo-cli.tgz" \
    DEVBOX_TEST_PASEO_DOWNLOAD_LOG="$workdir/paseo-download.log" \
    DEVBOX_TEST_PASEO_DOWNLOAD_FAIL="${DEVBOX_TEST_PASEO_DOWNLOAD_FAIL:-0}" \
    DEVBOX_TEST_LOG="$workdir/commands.log" \
    DEVBOX_TEST_PASEO_INSTALL_FAIL="${DEVBOX_TEST_PASEO_INSTALL_FAIL:-0}" \
    DEVBOX_TEST_PASEO_RUNTIME_LOG="$workdir/paseo-runtime.log" \
    DEVBOX_TEST_PASEO_TAILSCALE_LOG="$workdir/tailscale.log" \
    DEVBOX_TEST_PASEO_TAILSCALE_IP="${DEVBOX_TEST_PASEO_TAILSCALE_IP:-100.64.10.20}" \
    DEVBOX_TEST_PASEO_TAILSCALE_IP_FAIL="${DEVBOX_TEST_PASEO_TAILSCALE_IP_FAIL:-0}" \
    DEVBOX_TEST_PASEO_TAILSCALE_DNS="${DEVBOX_TEST_PASEO_TAILSCALE_DNS:-alice-devbox.example-tailnet.ts.net.}" \
    DEVBOX_TEST_PASEO_TAILSCALE_STATUS_FAIL="${DEVBOX_TEST_PASEO_TAILSCALE_STATUS_FAIL:-0}" \
    DEVBOX_TEST_PASEO_STATE_LOG="$workdir/paseo-state.log" \
    DEVBOX_TEST_PASEO_STATE_MOVE_FAIL="${DEVBOX_TEST_PASEO_STATE_MOVE_FAIL:-0}" \
    DEVBOX_TEST_PASEO_INSTALL_BOUNDARY_LOG="$workdir/paseo-install-boundary.log" \
    DEVBOX_TEST_PASEO_LAUNCHER_INSTALL_LOG="$workdir/paseo-launcher-install.log" \
    DEVBOX_TEST_PASEO_VERIFY_LOG="$workdir/paseo-verify.log" \
    DEVBOX_TEST_PASEO_VERIFY_FAIL="${DEVBOX_TEST_PASEO_VERIFY_FAIL:-0}" \
    DEVBOX_TEST_DAEMON_RELOAD_FAIL="${DEVBOX_TEST_DAEMON_RELOAD_FAIL:-0}" \
    DEV_USER="$test_user" \
    DEV_HOME="$workdir/home" \
    GCP_RUNTIME_BUCKET_FILE="$workdir/etc/devbox/runtime-bucket" \
    BOOTSTRAP_COMPLETE_FILE="$workdir/var/lib/devbox-bootstrap/complete" \
    PASEO_REQUIRED_FILE="$workdir/var/lib/devbox-runtime/paseo-required" \
    PASEO_SUCCESS_FILE="$workdir/var/lib/devbox-runtime/paseo-installed" \
    PASEO_NPM_PREFIX="$workdir/home/.local/share/paseo/npm" \
    PASEO_PACKAGE_DIR="$workdir/home/.local/share/paseo/npm/lib/node_modules/@getpaseo/cli" \
    PASEO_USER_BIN="$workdir/home/.local/share/paseo/npm/bin/paseo" \
    PASEO_BIN="$workdir/home/.local/bin/paseo" \
    PASEO_SYSTEM_BIN="$workdir/usr/local/bin/paseo" \
    PASEO_LEGACY_BIN="$workdir/usr/bin/paseo" \
    PASEO_CONFIG_DIR="$workdir/home/.paseo" \
    PASEO_CONFIG_FILE="$workdir/home/.paseo/config.json" \
    PASEO_DAEMON_RUNNER="$workdir/usr/local/bin/devbox-paseo-daemon" \
    PASEO_DAEMON_SERVICE_FILE="$workdir/etc/systemd/system/paseo.service" \
    DEVBOX_NODE_VERSION=22.22.2 \
    NPM_BIN="$workdir/fake-bin/npm" \
    TAILSCALE_BIN="$workdir/fake-bin/tailscale" \
    PATH="$workdir/fake-bin:$PATH" \
    bash -c 'set -euo pipefail; source "$1"; ensure_paseo' _ "$function_file"
}

run_agent_plugins_step() {
  local workdir="$1"
  local function_file="$workdir/ensure-agent-plugins.sh"

  extract_agent_plugins_step "$function_file"
    DEVBOX_TEST_LOG="$workdir/commands.log" \
    DEVBOX_TEST_PLUGIN_LOG="$workdir/plugin.log" \
    DEVBOX_TEST_PLUGIN_FAIL_COMMAND="${DEVBOX_TEST_PLUGIN_FAIL_COMMAND:-}" \
    DEVBOX_TEST_CODEX_NOT_LOGGED_IN="${DEVBOX_TEST_CODEX_NOT_LOGGED_IN:-0}" \
    DEV_USER="$test_user" \
    DEV_HOME="$workdir/home" \
    GCP_RUNTIME_BUCKET_FILE="$workdir/etc/devbox/runtime-bucket" \
    BOOTSTRAP_COMPLETE_FILE="$workdir/var/lib/devbox-bootstrap/complete" \
    CODEX_SUCCESS_FILE="$workdir/var/lib/devbox-runtime/codex-cli-installed" \
    CLAUDE_SUCCESS_FILE="$workdir/var/lib/devbox-runtime/claude-code-installed" \
    AGENT_PLUGINS_REQUIRED_FILE="$workdir/var/lib/devbox-runtime/agent-plugins-required" \
    AGENT_PLUGINS_SUCCESS_FILE="$workdir/var/lib/devbox-runtime/agent-plugins-installed" \
    CLAUDE_BIN="$workdir/fake-bin/claude" \
    CODEX_BIN="$workdir/fake-bin/codex" \
    PATH="$workdir/fake-bin:$PATH" \
    bash -c 'set -euo pipefail; source "$1"; ensure_agent_plugins' _ "$function_file"
}

run_tmux_plugins_step() {
  local workdir="$1"
  local function_file="$workdir/ensure-tmux-plugins.sh"

  extract_tmux_plugins_step "$function_file"
  DEVBOX_TEST_GIT_LOG="$workdir/git.log" \
    DEVBOX_TEST_GIT_FETCH_FAIL="${DEVBOX_TEST_GIT_FETCH_FAIL:-0}" \
    DEVBOX_TEST_TMUX_LOG="$workdir/tmux.log" \
    DEVBOX_TEST_TMUX_RELOAD_LOG="$workdir/tmux-reload.log" \
    DEV_USER="$test_user" \
    DEV_HOME="$workdir/home" \
    TMUX_PLUGINS_DIR="$workdir/opt/tmux-plugins" \
    TMUX_CONF_FILE="$workdir/home/.tmux.conf" \
    TMUX_BIN="$workdir/fake-bin/tmux" \
    TMUX_SOCKET="$workdir/tmux-socket" \
    DEVBOX_TMUX_RESURRECT_COMMIT=1111111111111111111111111111111111111111 \
    DEVBOX_TMUX_CONTINUUM_COMMIT=2222222222222222222222222222222222222222 \
    PATH="$workdir/fake-bin:$PATH" \
    bash -c 'set -euo pipefail; source "$1"; ensure_tmux_plugins' _ "$function_file"
}

expected_tmux_plugins_block() {
  local plugins_dir="$1"
  cat <<EOF
# >>> devbox-managed: tmux plugins >>>
set -g @continuum-restore 'on'
run-shell $plugins_dir/tmux-resurrect/resurrect.tmux
run-shell $plugins_dir/tmux-continuum/continuum.tmux
# keep last: setting status-right after this silently disables autosave
# <<< devbox-managed: tmux plugins <<<
EOF
}

seed_pinned_tmux_plugin_repos() {
  local workdir="$1"
  mkdir -p "$workdir/opt/tmux-plugins/tmux-resurrect/.git" \
    "$workdir/opt/tmux-plugins/tmux-continuum/.git"
  printf '%s\n' 1111111111111111111111111111111111111111 \
    > "$workdir/opt/tmux-plugins/tmux-resurrect/.git/FAKE_HEAD"
  printf '%s\n' 2222222222222222222222222222222222222222 \
    > "$workdir/opt/tmux-plugins/tmux-continuum/.git/FAKE_HEAD"
}

run_vscode_step() {
  local workdir="$1"
  local function_file="$workdir/ensure-vscode.sh"

  mkdir -p "$workdir/home"
  extract_vscode_step "$function_file"
  DEVBOX_TEST_LOG="$workdir/commands.log" \
    DEVBOX_TEST_VSCODE_LOG="$workdir/vscode.log" \
    DEVBOX_TEST_VSCODE_VERIFY_LOG="$workdir/vscode-verify.log" \
    DEVBOX_TEST_VSCODE_APT_FAIL="${DEVBOX_TEST_VSCODE_APT_FAIL:-0}" \
    DEVBOX_TEST_VSCODE_LAUNCHER_INSTALL_FAIL="${DEVBOX_TEST_VSCODE_LAUNCHER_INSTALL_FAIL:-0}" \
    DEVBOX_TEST_VSCODE_INSTALL_LOG="$workdir/vscode-install.log" \
    DEV_USER="$test_user" \
    DEV_HOME="$workdir/home" \
    GCP_RUNTIME_BUCKET_FILE="$workdir/etc/devbox/runtime-bucket" \
    BOOTSTRAP_COMPLETE_FILE="$workdir/var/lib/devbox-bootstrap/complete" \
    VSCODE_REQUIRED_FILE="$workdir/var/lib/devbox-runtime/vscode-required" \
    VSCODE_SUCCESS_FILE="$workdir/var/lib/devbox-runtime/vscode-installed" \
    VSCODE_BIN="$workdir/fake-bin/code" \
    VSCODE_LAUNCHER="$workdir/usr/local/bin/devbox-vscode" \
    VSCODE_VERSION=latest \
    APT_KEYRING_DIR="$workdir/etc/apt/keyrings" \
    APT_SOURCE_DIR="$workdir/etc/apt/sources.list.d" \
    PATH="$workdir/fake-bin:$PATH" \
    bash -c 'set -euo pipefail; source "$1"; ensure_vscode' _ "$function_file"
}

run_vscode_launcher() {
  local workdir="$1"
  DEVBOX_TEST_VSCODE_LAUNCH_LOG="$workdir/launcher.log" \
    DEVBOX_TEST_VSCODE_LOG="$workdir/launcher.log" \
    DEVBOX_TEST_VSCODE_SUDO_FAIL=1 \
    DEVBOX_VSCODE_BIN="$workdir/fake-bin/code" \
    DEVBOX_TAILSCALE_BIN="$workdir/fake-bin/tailscale" \
    PATH="$workdir/fake-bin:$PATH" \
    "$workdir/usr/local/bin/devbox-vscode"
}

test_matching_versions_are_noop() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/home/.nvm" \
    "$workdir/npm/@anthropic-ai/claude-code" \
    "$workdir/npm/chrome-devtools-mcp/build/src/bin" \
    "$workdir/data" \
    "$workdir/var/lib/containerd"
  printf '# fake nvm\n' > "$workdir/home/.nvm/nvm.sh"
  mkdir -p "$workdir/home/.nvm/versions/node/v22.0.0/bin"
  : > "$workdir/home/.nvm/versions/node/v22.0.0/bin/corepack"
  : > "$workdir/npm/@anthropic-ai/claude-code/package.json"
  : > "$workdir/npm/chrome-devtools-mcp/package.json"
  : > "$workdir/npm/chrome-devtools-mcp/build/src/bin/chrome-devtools-mcp.js"
  : > "$workdir/google-chrome"
  chmod 0755 "$workdir/google-chrome"
  make_stub_claude "$workdir/home/.local/bin/claude" ok
  printf '#!/bin/sh\n' > "$workdir/home/.local/bin/agy" && chmod 0755 "$workdir/home/.local/bin/agy"
  printf '%s %s none bind 0 0\n' "$workdir/data/containerd" "$workdir/var/lib/containerd" > "$workdir/fstab"
  seed_pinned_tmux_plugin_repos "$workdir"
  {
    printf 'set -g mouse on\n\n'
    expected_tmux_plugins_block "$workdir/opt/tmux-plugins"
  } > "$workdir/home/.tmux.conf"

  DEVBOX_TEST_LOG="$workdir/commands.log" \
    DEVBOX_DATA_MOUNT="$workdir/data" \
    DEVBOX_CONTAINERD_STATE_DIR="$workdir/var/lib/containerd" \
    DEVBOX_FSTAB="$workdir/fstab" \
    DEVBOX_DEV_HOME="$workdir/home" \
    DEVBOX_GCP_RUNTIME_BUCKET_FILE="$workdir/etc/devbox/runtime-bucket" \
    DEVBOX_CONNECTORS_FILE="$workdir/etc/devbox-connectors.json" \
    DEVBOX_BOOTSTRAP_COMPLETE_FILE="$workdir/var/lib/devbox-bootstrap/complete" \
    DEVBOX_CODEX_REQUIRED_FILE="$workdir/var/lib/devbox-runtime/codex-cli-required" \
    DEVBOX_CODEX_SUCCESS_FILE="$workdir/var/lib/devbox-runtime/codex-cli-installed" \
    DEVBOX_CODEX_INSTALLER_URL=https://chatgpt.com/codex/install.sh \
    DEVBOX_CODEX_INSTALL_DIR="$workdir/home/.local/bin" \
    DEVBOX_CODEX_BIN="$workdir/home/.local/bin/codex" \
    DEVBOX_PASEO_REQUIRED_FILE="$workdir/var/lib/devbox-runtime/paseo-required" \
    DEVBOX_PASEO_SUCCESS_FILE="$workdir/var/lib/devbox-runtime/paseo-installed" \
    DEVBOX_PASEO_NPM_PREFIX="$workdir/home/.local/share/paseo/npm" \
    DEVBOX_PASEO_PACKAGE_DIR="$workdir/home/.local/share/paseo/npm/lib/node_modules/@getpaseo/cli" \
    DEVBOX_PASEO_USER_BIN="$workdir/home/.local/share/paseo/npm/bin/paseo" \
    DEVBOX_PASEO_BIN="$workdir/home/.local/bin/paseo" \
    DEVBOX_PASEO_SYSTEM_BIN="$workdir/usr/local/bin/paseo" \
    DEVBOX_PASEO_CONFIG_DIR="$workdir/home/.paseo" \
    DEVBOX_PASEO_CONFIG_FILE="$workdir/home/.paseo/config.json" \
    DEVBOX_NEEDRESTART_PASEO_CONFIG_FILE="$workdir/etc/needrestart/conf.d/99-devbox-paseo.conf" \
    DEVBOX_INSTALL_DIR="$workdir/usr/local/bin" \
    DEVBOX_OPENCODE_ETC_DIR="$workdir/etc/opencode" \
    DEVBOX_RUNTIME_STATE_DIR="$workdir/var/lib/devbox-runtime" \
    DEVBOX_VSCODE_REQUIRED_FILE="$workdir/var/lib/devbox-runtime/vscode-required" \
    DEVBOX_VSCODE_SUCCESS_FILE="$workdir/var/lib/devbox-runtime/vscode-installed" \
    DEVBOX_VSCODE_BIN="$workdir/fake-bin/code" \
    DEVBOX_VSCODE_LAUNCHER="$workdir/usr/local/bin/devbox-vscode" \
    DEVBOX_CLAUDE_BIN="$workdir/home/.local/bin/claude" \
    DEVBOX_DEV_USER="$(id -un)" \
    DEVBOX_CLAUDE_SUCCESS_FILE="$workdir/var/lib/devbox-runtime/claude-code-installed" \
    DEVBOX_CLAUDE_REQUIRED_FILE="$workdir/var/lib/devbox-runtime/claude-code-required" \
    DEVBOX_CLAUDE_OLD_SYSTEM_BIN="$workdir/usr/bin/claude" \
    DEVBOX_CLAUDE_OLD_NPM_DIR="$workdir/npm/@anthropic-ai/claude-code" \
    DEVBOX_CLAUDE_NVM_ROOT="$workdir/home/.nvm/versions/node" \
    CLAUDE_BIN="$workdir/home/.local/bin/claude" \
    AGY_BIN="$workdir/home/.local/bin/agy" \
    DEV_USER="$(id -un)" \
    DEV_HOME="$workdir/home" \
    DEVBOX_AGENT_PLUGINS_REQUIRED_FILE="$workdir/var/lib/devbox-runtime/agent-plugins-required" \
    DEVBOX_AGENT_PLUGINS_SUCCESS_FILE="$workdir/var/lib/devbox-runtime/agent-plugins-installed" \
    DEVBOX_APT_KEYRING_DIR="$workdir/etc/apt/keyrings" \
    DEVBOX_APT_SOURCE_DIR="$workdir/etc/apt/sources.list.d" \
    DEVBOX_SHARE_KEYRING_DIR="$workdir/usr/share/keyrings" \
    DEVBOX_NPM_GLOBAL_DIR="$workdir/npm" \
    DEVBOX_NODE_BIN="$workdir/fake-bin/node" \
    DEVBOX_NPM_BIN="$workdir/fake-bin/npm" \
    DEVBOX_CHROME_BIN="$workdir/google-chrome" \
    DEVBOX_TAILSCALE_VERSION="1.0.0" \
    DEVBOX_DOCKER_CE_VERSION="5:1.0.0-1~ubuntu.24.04~noble" \
    DEVBOX_GH_VERSION="2.0.0" \
    DEVBOX_SYSTEM_NODE_VERSION="22.0.0-1nodesource1" \
    DEVBOX_NVM_VERSION="0.40.0" \
    DEVBOX_NVM_INSTALL_SHA256="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" \
    DEVBOX_NODE_VERSION="22.0.0" \
    DEVBOX_GOOGLE_CHROME_VERSION="1.0.0-1" \
    DEVBOX_CHROME_DEVTOOLS_MCP_VERSION="1.0.0" \
    DEVBOX_AWS_CLI_VERSION="2.0.0" \
    DEVBOX_AWS_CLI_INSTALL_SHA256="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" \
    DEVBOX_PASEO_CLI_VERSION="0.1.107" \
    DEVBOX_PASEO_CLI_TARBALL_SHA256="eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee" \
    DEVBOX_TMUX_PLUGINS_DIR="$workdir/opt/tmux-plugins" \
    DEVBOX_TMUX_CONF_FILE="$workdir/home/.tmux.conf" \
    DEVBOX_TMUX_BIN="$workdir/fake-bin/tmux" \
    DEVBOX_TMUX_RESURRECT_COMMIT=1111111111111111111111111111111111111111 \
    DEVBOX_TMUX_CONTINUUM_COMMIT=2222222222222222222222222222222222222222 \
    PATH="$workdir/fake-bin:$PATH" \
    "$repo_root/scripts/devbox-toolchain" >"$workdir/toolchain-test.out"

  grep -qF "devbox-toolchain complete" "$workdir/toolchain-test.out" || fail "toolchain did not complete"
  for tool in sentry cx hog gh clickup; do
    grep -qxF "integration $tool" "$workdir/commands.log" || fail "missing dev-user update for $tool"
  done
  if [ -f "$workdir/commands.log" ] && grep -Eq 'apt-get .* install|npm install' "$workdir/commands.log"; then
    cat "$workdir/commands.log" >&2
    fail "matching versions should not call apt-get install or npm install"
  fi
  if [ -f "$workdir/commands.log" ] && grep -q 'systemctl stop' "$workdir/commands.log"; then
    fail "already-mounted containerd dir should not trigger a migration"
  fi
  if grep -Eq '^systemctl enable --now (tailscaled|docker)$' "$workdir/commands.log"; then
    fail "healthy Docker and Tailscale services must not implicitly reload systemd"
  fi
  [ "$(wc -l < "$workdir/fstab")" -eq 1 ] || fail "fstab entry should not be duplicated when already present"
}

run_apt_pin_step() {
  local workdir="$1" installed="$2" desired="$3"
  local function_file="$workdir/apt-pin.sh"

  {
    printf '%s\n' 'APT_GET=(apt-get -o DPkg::Lock::Timeout=300)' 'apt_updated=false' 'apt_needs_update=false'
    for fn in apt_update_if_needed dpkg_version ensure_apt_package_version; do
      sed -n "/^${fn}()/,/^}/p" "$repo_root/scripts/devbox-toolchain"
    done
  } > "$function_file"
  grep -q '^ensure_apt_package_version()' "$function_file" || fail "could not extract ensure_apt_package_version"

  # The fake dpkg-query reports nodejs at $DEVBOX_SYSTEM_NODE_VERSION.
  DEVBOX_TEST_LOG="$workdir/commands.log" \
    DEVBOX_SYSTEM_NODE_VERSION="$installed" \
    PATH="$workdir/fake-bin:$PATH" \
    bash -c 'set -euo pipefail; source "$1"; ensure_apt_package_version nodejs "$2"' \
    _ "$function_file" "$desired" > "$workdir/apt-pin.out"
}

# A dev's manual `apt upgrade` can move a pinned package past its pin. apt
# refuses the downgrade (exit 100), which used to fail every converge on that
# box until the pin was bumped. Converge never downgrades, so a newer installed
# version is kept and the step succeeds.
test_apt_pin_keeps_newer_installed_version() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  run_apt_pin_step "$workdir" 22.23.4-1nodesource1 22.23.2-1nodesource1 \
    || fail "a newer installed version must not fail the pinned package step"

  if [ -f "$workdir/commands.log" ] && grep -q 'install' "$workdir/commands.log"; then
    cat "$workdir/commands.log" >&2
    fail "a newer installed version must not trigger a downgrade install"
  fi
  grep -qxF 'nodejs: installed 22.23.4-1nodesource1 is newer than pinned 22.23.2-1nodesource1; keeping it' \
    "$workdir/apt-pin.out" || fail "keeping a newer version was not reported"
}

test_apt_pin_upgrades_older_installed_version() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  run_apt_pin_step "$workdir" 22.23.2-1nodesource1 22.23.5-1nodesource1

  grep -qxF 'apt-get -o DPkg::Lock::Timeout=300 install -y nodejs=22.23.5-1nodesource1' \
    "$workdir/commands.log" || fail "an older installed version was not upgraded to the pin"
}

# Boxes built before the containerd bind mount existed: /var/lib/containerd is
# a plain root-volume dir. The toolchain must stop docker/containerd, discard
# the old store, bind-mount /data/containerd over it, and persist the fstab
# entry.
# Runs the real dev-user commands against a fake nvm whose Node ships npm but,
# like Node 25+, no Corepack.
run_nvm_step() {
  local workdir="$1"
  local function_file="$workdir/ensure-nvm.sh"
  local bin="$workdir/home/.nvm/versions/node/v26.0.0/bin"

  mkdir -p "$workdir/fake-bin" "$bin"
  {
    grep '^COREPACK_VERSION=' "$repo_root/scripts/devbox-toolchain" || true
    for fn in shell_quote ensure_nvm_and_dev_node; do
      sed -n "/^${fn}()/,/^}/p" "$repo_root/scripts/devbox-toolchain"
    done
  } > "$function_file"
  grep -q '^ensure_nvm_and_dev_node()' "$function_file" || fail "could not extract ensure_nvm_and_dev_node"

  cat > "$workdir/home/.nvm/nvm.sh" <<'EOF'
nvm() {
  if [ "$1" = --version ]; then echo 0.40.0; else echo "nvm $*" >> "$DEVBOX_TEST_LOG"; fi
}
EOF
  cat > "$workdir/fake-bin/sudo" <<'EOF'
#!/usr/bin/env bash
[ "$1" = -u ] && [ "$2" = "$DEV_USER" ] && [ "$3" = -H ] || exit 1
shift 3
HOME="$DEV_HOME" exec "$@"
EOF
  cat > "$bin/npm" <<'EOF'
#!/usr/bin/env bash
echo "npm $* cwd=$PWD" >> "$DEVBOX_TEST_LOG"
[ "${DEVBOX_TEST_NPM_FAIL:-0}" = 0 ] || exit 1
touch "$(dirname "$0")/corepack" "$(dirname "$0")/pnpm" "$(dirname "$0")/yarn"
EOF
  chmod 0755 "$workdir/fake-bin/sudo" "$bin/npm"

  env \
    DEVBOX_TEST_LOG="$workdir/commands.log" \
    DEV_USER="$(id -un)" \
    DEV_HOME="$workdir/home" \
    DEVBOX_NVM_VERSION=0.40.0 \
    DEVBOX_NODE_VERSION=26.0.0 \
    PATH="$workdir/fake-bin:$PATH" \
    bash -c 'set -euo pipefail; source "$1"; ensure_nvm_and_dev_node' _ "$function_file"
}

test_nvm_node_gets_corepack_once() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  run_nvm_step "$workdir" >/dev/null || fail "nvm step failed"
  run_nvm_step "$workdir" >/dev/null || fail "second nvm step failed"

  [ "$(grep -cE "^npm install -g corepack@[0-9.]+ cwd=$workdir/home\$" "$workdir/commands.log")" -eq 1 ] \
    || fail "corepack must be installed exactly once, from the dev home: $(cat "$workdir/commands.log")"
  [ "$(sed -n '2p' "$workdir/commands.log" | cut -d' ' -f1)" = npm ] \
    || fail "corepack must be in place before the default Node moves"
  grep -qx 'nvm alias default 26.0.0' "$workdir/commands.log" || fail "default Node was not set"
}

test_nvm_node_keeps_dev_installed_pnpm() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  mkdir -p "$workdir/home/.nvm/versions/node/v26.0.0/bin"
  printf 'dev pnpm\n' > "$workdir/home/.nvm/versions/node/v26.0.0/bin/pnpm"
  run_nvm_step "$workdir" >/dev/null || fail "nvm step failed"

  ! grep -q '^npm ' "$workdir/commands.log" || fail "npm refuses to replace the dev's own pnpm (EEXIST)"
  grep -qx 'dev pnpm' "$workdir/home/.nvm/versions/node/v26.0.0/bin/pnpm" || fail "the dev's pnpm was replaced"
  grep -qx 'nvm alias default 26.0.0' "$workdir/commands.log" || fail "default Node was not set"
}

test_nvm_node_corepack_failure_keeps_old_default() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  if DEVBOX_TEST_NPM_FAIL=1 run_nvm_step "$workdir" >/dev/null 2>&1; then
    fail "a failed corepack install must fail the step so the next converge retries"
  fi
  ! grep -q 'nvm alias default' "$workdir/commands.log" || fail "the default moved to a Node without pnpm"
}

test_containerd_migration() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/home/.nvm" \
    "$workdir/npm/@anthropic-ai/claude-code" \
    "$workdir/npm/chrome-devtools-mcp/build/src/bin" \
    "$workdir/data" \
    "$workdir/var/lib/containerd/io.containerd.content.v1.content"
  printf '# fake nvm\n' > "$workdir/home/.nvm/nvm.sh"
  mkdir -p "$workdir/home/.nvm/versions/node/v22.0.0/bin"
  : > "$workdir/home/.nvm/versions/node/v22.0.0/bin/corepack"
  : > "$workdir/npm/@anthropic-ai/claude-code/package.json"
  : > "$workdir/npm/chrome-devtools-mcp/package.json"
  : > "$workdir/npm/chrome-devtools-mcp/build/src/bin/chrome-devtools-mcp.js"
  : > "$workdir/google-chrome"
  chmod 0755 "$workdir/google-chrome"
  : > "$workdir/var/lib/containerd/io.containerd.content.v1.content/old-layer"
  : > "$workdir/fstab"
  make_stub_claude "$workdir/home/.local/bin/claude" ok
  printf '#!/bin/sh\n' > "$workdir/home/.local/bin/agy" && chmod 0755 "$workdir/home/.local/bin/agy"

  DEVBOX_TEST_LOG="$workdir/commands.log" \
    DEVBOX_TEST_CONTAINERD_MOUNTED_RC=1 \
    DEVBOX_DATA_MOUNT="$workdir/data" \
    DEVBOX_CONTAINERD_STATE_DIR="$workdir/var/lib/containerd" \
    DEVBOX_FSTAB="$workdir/fstab" \
    DEVBOX_DEV_HOME="$workdir/home" \
    DEVBOX_GCP_RUNTIME_BUCKET_FILE="$workdir/etc/devbox/runtime-bucket" \
    DEVBOX_CONNECTORS_FILE="$workdir/etc/devbox-connectors.json" \
    DEVBOX_BOOTSTRAP_COMPLETE_FILE="$workdir/var/lib/devbox-bootstrap/complete" \
    DEVBOX_CODEX_REQUIRED_FILE="$workdir/var/lib/devbox-runtime/codex-cli-required" \
    DEVBOX_CODEX_SUCCESS_FILE="$workdir/var/lib/devbox-runtime/codex-cli-installed" \
    DEVBOX_CODEX_INSTALLER_URL=https://chatgpt.com/codex/install.sh \
    DEVBOX_CODEX_INSTALL_DIR="$workdir/home/.local/bin" \
    DEVBOX_CODEX_BIN="$workdir/home/.local/bin/codex" \
    DEVBOX_PASEO_REQUIRED_FILE="$workdir/var/lib/devbox-runtime/paseo-required" \
    DEVBOX_PASEO_SUCCESS_FILE="$workdir/var/lib/devbox-runtime/paseo-installed" \
    DEVBOX_PASEO_NPM_PREFIX="$workdir/home/.local/share/paseo/npm" \
    DEVBOX_PASEO_PACKAGE_DIR="$workdir/home/.local/share/paseo/npm/lib/node_modules/@getpaseo/cli" \
    DEVBOX_PASEO_USER_BIN="$workdir/home/.local/share/paseo/npm/bin/paseo" \
    DEVBOX_PASEO_BIN="$workdir/home/.local/bin/paseo" \
    DEVBOX_PASEO_SYSTEM_BIN="$workdir/usr/local/bin/paseo" \
    DEVBOX_PASEO_CONFIG_DIR="$workdir/home/.paseo" \
    DEVBOX_PASEO_CONFIG_FILE="$workdir/home/.paseo/config.json" \
    DEVBOX_NEEDRESTART_PASEO_CONFIG_FILE="$workdir/etc/needrestart/conf.d/99-devbox-paseo.conf" \
    DEVBOX_INSTALL_DIR="$workdir/usr/local/bin" \
    DEVBOX_OPENCODE_ETC_DIR="$workdir/etc/opencode" \
    DEVBOX_RUNTIME_STATE_DIR="$workdir/var/lib/devbox-runtime" \
    DEVBOX_VSCODE_REQUIRED_FILE="$workdir/var/lib/devbox-runtime/vscode-required" \
    DEVBOX_VSCODE_SUCCESS_FILE="$workdir/var/lib/devbox-runtime/vscode-installed" \
    DEVBOX_VSCODE_BIN="$workdir/fake-bin/code" \
    DEVBOX_VSCODE_LAUNCHER="$workdir/usr/local/bin/devbox-vscode" \
    DEVBOX_CLAUDE_BIN="$workdir/home/.local/bin/claude" \
    DEVBOX_DEV_USER="$(id -un)" \
    DEVBOX_CLAUDE_SUCCESS_FILE="$workdir/var/lib/devbox-runtime/claude-code-installed" \
    DEVBOX_CLAUDE_REQUIRED_FILE="$workdir/var/lib/devbox-runtime/claude-code-required" \
    DEVBOX_CLAUDE_OLD_SYSTEM_BIN="$workdir/usr/bin/claude" \
    DEVBOX_CLAUDE_OLD_NPM_DIR="$workdir/npm/@anthropic-ai/claude-code" \
    DEVBOX_CLAUDE_NVM_ROOT="$workdir/home/.nvm/versions/node" \
    CLAUDE_BIN="$workdir/home/.local/bin/claude" \
    AGY_BIN="$workdir/home/.local/bin/agy" \
    DEV_USER="$(id -un)" \
    DEV_HOME="$workdir/home" \
    DEVBOX_AGENT_PLUGINS_REQUIRED_FILE="$workdir/var/lib/devbox-runtime/agent-plugins-required" \
    DEVBOX_AGENT_PLUGINS_SUCCESS_FILE="$workdir/var/lib/devbox-runtime/agent-plugins-installed" \
    DEVBOX_APT_KEYRING_DIR="$workdir/etc/apt/keyrings" \
    DEVBOX_APT_SOURCE_DIR="$workdir/etc/apt/sources.list.d" \
    DEVBOX_SHARE_KEYRING_DIR="$workdir/usr/share/keyrings" \
    DEVBOX_NPM_GLOBAL_DIR="$workdir/npm" \
    DEVBOX_NODE_BIN="$workdir/fake-bin/node" \
    DEVBOX_NPM_BIN="$workdir/fake-bin/npm" \
    DEVBOX_CHROME_BIN="$workdir/google-chrome" \
    DEVBOX_TAILSCALE_VERSION="1.0.0" \
    DEVBOX_DOCKER_CE_VERSION="5:1.0.0-1~ubuntu.24.04~noble" \
    DEVBOX_GH_VERSION="2.0.0" \
    DEVBOX_SYSTEM_NODE_VERSION="22.0.0-1nodesource1" \
    DEVBOX_NVM_VERSION="0.40.0" \
    DEVBOX_NVM_INSTALL_SHA256="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" \
    DEVBOX_NODE_VERSION="22.0.0" \
    DEVBOX_GOOGLE_CHROME_VERSION="1.0.0-1" \
    DEVBOX_CHROME_DEVTOOLS_MCP_VERSION="1.0.0" \
    DEVBOX_AWS_CLI_VERSION="2.0.0" \
    DEVBOX_AWS_CLI_INSTALL_SHA256="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" \
    DEVBOX_PASEO_CLI_VERSION="0.1.107" \
    DEVBOX_PASEO_CLI_TARBALL_SHA256="eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee" \
    DEVBOX_TMUX_PLUGINS_DIR="$workdir/opt/tmux-plugins" \
    DEVBOX_TMUX_CONF_FILE="$workdir/home/.tmux.conf" \
    DEVBOX_TMUX_BIN="$workdir/fake-bin/tmux" \
    DEVBOX_TMUX_RESURRECT_COMMIT=1111111111111111111111111111111111111111 \
    DEVBOX_TMUX_CONTINUUM_COMMIT=2222222222222222222222222222222222222222 \
    PATH="$workdir/fake-bin:$PATH" \
    "$repo_root/scripts/devbox-toolchain" >"$workdir/toolchain-test.out"

  grep -qF "devbox-toolchain complete" "$workdir/toolchain-test.out" || fail "toolchain did not complete during migration"
  grep -q 'systemctl stop docker.socket docker.service containerd.service' "$workdir/commands.log" \
    || fail "migration should stop docker and containerd before moving the store"
  grep -q "mount --bind $workdir/data/containerd $workdir/var/lib/containerd" "$workdir/commands.log" \
    || fail "migration should bind-mount the data-volume containerd dir"
  grep -q 'systemctl start containerd.service docker.service' "$workdir/commands.log" \
    || fail "migration should restart containerd and docker"
  [ ! -e "$workdir/var/lib/containerd/io.containerd.content.v1.content" ] \
    || fail "migration should discard the old root-volume containerd store"
  grep -qF "$workdir/data/containerd $workdir/var/lib/containerd none bind 0 0" "$workdir/fstab" \
    || fail "migration should persist the containerd fstab entry"
  [ -d "$workdir/data/containerd" ] || fail "migration should create /data/containerd"
}

test_agent_plugins_new_gcp_bootstrap_and_post_success_noop() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/home" "$workdir/etc/devbox" "$workdir/var/lib/devbox-runtime"
  : > "$workdir/etc/devbox/runtime-bucket"
  : > "$workdir/var/lib/devbox-runtime/codex-cli-installed"
  : > "$workdir/var/lib/devbox-runtime/claude-code-installed"

  run_agent_plugins_step "$workdir"

  mapfile -t commands < "$workdir/plugin.log"
  [ "${#commands[@]}" -eq 6 ] || fail "new GCP bootstrap did not run all six plugin commands"
  [ "${commands[0]}" = "claude plugin marketplace add https://github.com/anthropics/claude-plugins-official.git --scope user" ] \
    || fail "Claude official marketplace was not added at user scope"
  [ "${commands[1]}" = "claude plugin install superpowers@claude-plugins-official --scope user" ] \
    || fail "Superpowers was not installed for Claude Code"
  [ "${commands[2]}" = "claude plugin marketplace add https://github.com/openai/codex-plugin-cc.git --scope user" ] \
    || fail "OpenAI Codex marketplace was not added to Claude Code"
  [ "${commands[3]}" = "claude plugin install codex@openai-codex --scope user" ] \
    || fail "Codex plugin was not installed for Claude Code"
  [ "${commands[4]}" = "codex login status" ] \
    || fail "Codex authentication was not checked before official marketplace use"
  [ "${commands[5]}" = "codex plugin add superpowers@openai-curated" ] \
    || fail "Superpowers was not installed for Codex from the official marketplace"
  if grep -q 'obra/superpowers' "$workdir/plugin.log"; then
    fail "Codex Superpowers must come from openai-curated, not a personal marketplace clone"
  fi
  [ ! -e "$workdir/var/lib/devbox-runtime/agent-plugins-required" ] \
    || fail "successful plugin install did not clear retry marker"
  [ -e "$workdir/var/lib/devbox-runtime/agent-plugins-installed" ] \
    || fail "successful plugin install did not create success marker"

  mkdir -p "$workdir/var/lib/devbox-bootstrap"
  : > "$workdir/var/lib/devbox-bootstrap/complete"
  run_agent_plugins_step "$workdir"
  [ "$(wc -l < "$workdir/plugin.log")" -eq 6 ] \
    || fail "plugin commands reran after successful provisioning"
}

test_agent_plugins_defers_codex_until_login_without_failing() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/home" "$workdir/etc/devbox" "$workdir/var/lib/devbox-runtime"
  : > "$workdir/etc/devbox/runtime-bucket"
  : > "$workdir/var/lib/devbox-runtime/codex-cli-installed"
  : > "$workdir/var/lib/devbox-runtime/claude-code-installed"

  DEVBOX_TEST_CODEX_NOT_LOGGED_IN=1 run_agent_plugins_step "$workdir"
  [ "$(wc -l < "$workdir/plugin.log")" -eq 5 ] \
    || fail "logged-out bootstrap did not stop after the Codex login check"
  ! grep -qF "codex plugin add" "$workdir/plugin.log" \
    || fail "logged-out bootstrap attempted to install from the unavailable official marketplace"
  [ -e "$workdir/var/lib/devbox-runtime/agent-plugins-required" ] \
    || fail "logged-out bootstrap did not retain its retry marker"
  [ ! -e "$workdir/var/lib/devbox-runtime/agent-plugins-installed" ] \
    || fail "logged-out bootstrap created a false success marker"

  run_agent_plugins_step "$workdir"
  [ "$(wc -l < "$workdir/plugin.log")" -eq 11 ] \
    || fail "plugin provisioning did not retry after Codex login"
  [ ! -e "$workdir/var/lib/devbox-runtime/agent-plugins-required" ] \
    || fail "successful post-login retry did not clear its marker"
  [ -e "$workdir/var/lib/devbox-runtime/agent-plugins-installed" ] \
    || fail "successful post-login retry did not create its marker"
}

test_agent_plugins_skip_existing_gcp_and_aws() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p \
    "$workdir/home" \
    "$workdir/etc/devbox" \
    "$workdir/var/lib/devbox-bootstrap" \
    "$workdir/var/lib/devbox-runtime"
  : > "$workdir/etc/devbox/runtime-bucket"
  : > "$workdir/var/lib/devbox-bootstrap/complete"
  : > "$workdir/var/lib/devbox-runtime/codex-cli-installed"
  : > "$workdir/var/lib/devbox-runtime/claude-code-installed"

  run_agent_plugins_step "$workdir"
  [ ! -e "$workdir/plugin.log" ] || fail "existing GCP box installed agent plugins"
  [ ! -e "$workdir/var/lib/devbox-runtime/agent-plugins-required" ] \
    || fail "existing GCP box armed plugin provisioning"

  rm -f "$workdir/etc/devbox/runtime-bucket" "$workdir/var/lib/devbox-bootstrap/complete"
  run_agent_plugins_step "$workdir"
  [ ! -e "$workdir/plugin.log" ] || fail "AWS box installed agent plugins"
  [ ! -e "$workdir/var/lib/devbox-runtime/agent-plugins-required" ] \
    || fail "AWS box armed plugin provisioning"
}

test_agent_plugins_wait_for_codex_and_retry_after_bootstrap() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/home" "$workdir/etc/devbox" "$workdir/var/lib/devbox-runtime"
  : > "$workdir/etc/devbox/runtime-bucket"
  : > "$workdir/var/lib/devbox-runtime/claude-code-installed"

  if run_agent_plugins_step "$workdir"; then
    fail "agent plugin provisioning succeeded before Codex was ready"
  fi
  [ -e "$workdir/var/lib/devbox-runtime/agent-plugins-required" ] \
    || fail "plugin provisioning did not retain its retry marker while waiting for Codex"
  [ ! -e "$workdir/plugin.log" ] \
    || fail "plugin commands ran before Codex installation completed"

  : > "$workdir/var/lib/devbox-runtime/codex-cli-installed"
  if DEVBOX_TEST_PLUGIN_FAIL_COMMAND="claude plugin install codex@openai-codex --scope user" \
      run_agent_plugins_step "$workdir"; then
    fail "failed Claude plugin install unexpectedly succeeded"
  fi
  [ -e "$workdir/var/lib/devbox-runtime/agent-plugins-required" ] \
    || fail "failed plugin install did not retain retry marker"
  [ ! -e "$workdir/var/lib/devbox-runtime/agent-plugins-installed" ] \
    || fail "failed plugin install created a false success marker"

  mkdir -p "$workdir/var/lib/devbox-bootstrap"
  : > "$workdir/var/lib/devbox-bootstrap/complete"
  run_agent_plugins_step "$workdir"
  [ "$(wc -l < "$workdir/plugin.log")" -eq 10 ] \
    || fail "plugin provisioning did not stop at failure and retry all idempotent commands"
  [ ! -e "$workdir/var/lib/devbox-runtime/agent-plugins-required" ] \
    || fail "successful plugin retry did not clear retry marker"
  [ -e "$workdir/var/lib/devbox-runtime/agent-plugins-installed" ] \
    || fail "successful plugin retry did not create success marker"
}

test_agent_plugins_wait_for_claude() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/home" "$workdir/var/lib/devbox-runtime" "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"
  : > "$workdir/var/lib/devbox-runtime/agent-plugins-required"
  : > "$workdir/var/lib/devbox-runtime/codex-cli-installed"
  # claude marker deliberately absent

  if run_agent_plugins_step "$workdir" >/dev/null 2>&1; then
    fail "agent-plugins ran without a verified claude install"
  fi
  [ ! -f "$workdir/var/lib/devbox-runtime/agent-plugins-installed" ] \
    || fail "agent-plugins recorded success without claude"
}

# make_stub_claude "ok" writes a claude that accepts any invocation
# whatsoever and exits 0 -- a binary that is present, executable, and would
# satisfy every check an executable-bit gate can make. Under
# [ -x "$CLAUDE_BIN" ] this stub would let all the plugin commands run and
# "succeed" against it, so the concern would return 0 and write its success
# marker. No CLAUDE_SUCCESS_FILE is ever seeded here, so the marker gate must
# reject it anyway, before a single plugin command is attempted.
test_agent_plugins_ignores_a_present_but_unverified_claude() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/home" "$workdir/var/lib/devbox-runtime" "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"
  : > "$workdir/var/lib/devbox-runtime/agent-plugins-required"
  : > "$workdir/var/lib/devbox-runtime/codex-cli-installed"
  make_stub_claude "$workdir/fake-bin/claude" ok
  # claude marker deliberately absent

  if run_agent_plugins_step "$workdir" >/dev/null 2>&1; then
    fail "agent-plugins ran against a claude that the contract would reject"
  fi
  [ ! -e "$workdir/plugin.log" ] \
    || fail "agent-plugins invoked plugin commands without a verified claude install"
  [ ! -f "$workdir/var/lib/devbox-runtime/agent-plugins-installed" ] \
    || fail "agent-plugins recorded success without a verified claude install"
}

test_codex_new_gcp_bootstrap_and_post_success_noop() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  make_fake_codex_installer "$workdir/install.sh"
  mkdir -p "$workdir/home" "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"

  run_codex_step "$workdir"

  [ -x "$workdir/home/.local/bin/codex" ] || fail "new GCP bootstrap did not install Codex"
  [ ! -e "$workdir/var/lib/devbox-runtime/codex-cli-required" ] \
    || fail "successful Codex install did not clear retry marker"
  grep -q "non_interactive=1 release=unset dir=$workdir/home/.local/bin home=$workdir/home" \
    "$workdir/install.log" || fail "Codex installer did not receive the expected unpinned non-interactive environment"
  if [ ! -f "$workdir/verify.log" ] \
      || ! grep -qxF "verify -u $test_user -H env HOME=$workdir/home $workdir/home/.local/bin/codex --version" \
        "$workdir/verify.log"; then
    fail "Codex command was not verified through the dev-user boundary"
  fi
  [ -e "$workdir/var/lib/devbox-runtime/codex-cli-installed" ] \
    || fail "successful Codex install did not create success marker"
  if [ ! -f "$workdir/state.log" ] \
      || ! grep -qxF \
        "mv -f $workdir/var/lib/devbox-runtime/codex-cli-required $workdir/var/lib/devbox-runtime/codex-cli-installed" \
        "$workdir/state.log"; then
    fail "successful Codex install did not atomically transition retry state to success"
  fi

  mkdir -p "$workdir/var/lib/devbox-bootstrap"
  : > "$workdir/var/lib/devbox-bootstrap/complete"
  run_codex_step "$workdir"
  [ "$(wc -l < "$workdir/install.log")" -eq 1 ] \
    || fail "Codex installer reran after successful bootstrap"
}

test_codex_skips_existing_gcp_and_aws() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  make_fake_codex_installer "$workdir/install.sh"
  mkdir -p "$workdir/home" "$workdir/etc/devbox" "$workdir/var/lib/devbox-bootstrap"
  : > "$workdir/etc/devbox/runtime-bucket"
  : > "$workdir/var/lib/devbox-bootstrap/complete"

  run_codex_step "$workdir"
  [ ! -e "$workdir/install.log" ] || fail "existing GCP box installed Codex"

  rm -f "$workdir/etc/devbox/runtime-bucket" "$workdir/var/lib/devbox-bootstrap/complete"
  run_codex_step "$workdir"
  [ ! -e "$workdir/install.log" ] || fail "AWS box installed Codex"
}

test_codex_failure_marker_retries_after_bootstrap() {
  local installer
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  make_fake_codex_installer "$workdir/install.sh"
  mkdir -p "$workdir/home" "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"

  if DEVBOX_TEST_CODEX_INSTALL_FAIL=1 run_codex_step "$workdir"; then
    fail "failed Codex installer unexpectedly succeeded"
  fi
  [ -e "$workdir/var/lib/devbox-runtime/codex-cli-required" ] \
    || fail "failed Codex install did not retain retry marker"
  [ ! -e "$workdir/var/lib/devbox-runtime/codex-cli-installed" ] \
    || fail "failed Codex install created a false success marker"
  installer="$(awk '$1 == "download" { print $2; exit }' "$workdir/download.log")"
  [ -n "$installer" ] || fail "failed Codex install did not record its temporary file"
  [ ! -e "$installer" ] || fail "failed Codex install leaked its temporary file"

  mkdir -p "$workdir/var/lib/devbox-bootstrap"
  : > "$workdir/var/lib/devbox-bootstrap/complete"
  run_codex_step "$workdir"
  [ -x "$workdir/home/.local/bin/codex" ] || fail "Codex retry did not install the command"
  [ ! -e "$workdir/var/lib/devbox-runtime/codex-cli-required" ] \
    || fail "successful Codex retry did not clear marker"
  [ "$(wc -l < "$workdir/install.log")" -eq 2 ] \
    || fail "Codex retry did not run exactly once after the initial failure"
}

test_codex_chmod_failure_keeps_marker_and_cleans_installer() {
  local installer
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  make_fake_codex_installer "$workdir/install.sh"
  mkdir -p "$workdir/home" "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"

  if DEVBOX_TEST_CODEX_CHMOD_FAIL=1 run_codex_step "$workdir"; then
    fail "failed Codex installer chmod unexpectedly succeeded"
  fi
  [ -e "$workdir/var/lib/devbox-runtime/codex-cli-required" ] \
    || fail "failed Codex installer chmod did not retain retry marker"
  [ ! -e "$workdir/var/lib/devbox-runtime/codex-cli-installed" ] \
    || fail "failed Codex installer chmod created a false success marker"
  [ ! -e "$workdir/install.log" ] \
    || fail "Codex installer ran after chmod failed"

  installer="$(awk '$1 == "chmod" { print $3 }' "$workdir/chmod.log")"
  [ -n "$installer" ] || fail "Codex installer chmod was not attempted"
  [ ! -e "$installer" ] || fail "failed Codex installer chmod leaked its temporary file"
}

test_codex_success_tombstone_prevents_rearm() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  make_fake_codex_installer "$workdir/install.sh"
  mkdir -p "$workdir/home" "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"

  run_codex_step "$workdir"
  [ -e "$workdir/var/lib/devbox-runtime/codex-cli-installed" ] \
    || fail "successful Codex install did not create a durable success marker"

  run_codex_step "$workdir"
  [ "$(wc -l < "$workdir/install.log")" -eq 1 ] \
    || fail "Codex installer reran while the same bootstrap was still incomplete"
  # Two readings, not one: the install verified the binary, and the second
  # converge re-read --version after running the vendor updater. What must
  # NOT repeat is the install itself, asserted above.
  [ "$(wc -l < "$workdir/verify.log")" -eq 2 ] \
    || fail "the already-installed converge did not re-read the Codex version after updating"
  [ ! -e "$workdir/var/lib/devbox-runtime/codex-cli-required" ] \
    || fail "successful Codex install re-armed the retry marker"
}

test_codex_download_failure_keeps_marker_and_cleans_installer() {
  local installer
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  make_fake_codex_installer "$workdir/install.sh"
  mkdir -p "$workdir/home" "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"

  if DEVBOX_TEST_CODEX_DOWNLOAD_FAIL=1 run_codex_step "$workdir"; then
    fail "failed Codex installer download unexpectedly succeeded"
  fi
  [ -e "$workdir/var/lib/devbox-runtime/codex-cli-required" ] \
    || fail "failed Codex installer download did not retain retry marker"
  [ ! -e "$workdir/var/lib/devbox-runtime/codex-cli-installed" ] \
    || fail "failed Codex installer download created a false success marker"
  [ ! -e "$workdir/install.log" ] || fail "Codex installer ran after download failed"
  [ ! -e "$workdir/verify.log" ] || fail "Codex command was verified after download failed"
  [ ! -e "$workdir/home/.local/bin/codex" ] || fail "failed Codex download produced a command"

  installer="$(awk '$1 == "download" { print $2; exit }' "$workdir/download.log")"
  [ -n "$installer" ] || fail "failed Codex download did not record its temporary file"
  [ ! -e "$installer" ] || fail "failed Codex installer download leaked its temporary file"
}

test_codex_verification_failure_keeps_marker_and_cleans_installer() {
  local installer
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  make_fake_codex_installer "$workdir/install.sh"
  mkdir -p "$workdir/home" "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"

  if DEVBOX_TEST_CODEX_VERIFY_FAIL=1 run_codex_step "$workdir"; then
    fail "failed Codex command verification unexpectedly succeeded"
  fi
  [ -e "$workdir/var/lib/devbox-runtime/codex-cli-required" ] \
    || fail "failed Codex command verification did not retain retry marker"
  [ ! -e "$workdir/var/lib/devbox-runtime/codex-cli-installed" ] \
    || fail "failed Codex command verification created a false success marker"
  [ "$(wc -l < "$workdir/install.log")" -eq 1 ] \
    || fail "Codex installer did not complete before verification failure"
  if [ ! -f "$workdir/verify.log" ] \
      || ! grep -qxF "verify -u $test_user -H env HOME=$workdir/home $workdir/home/.local/bin/codex --version" \
        "$workdir/verify.log"; then
    fail "failed Codex verification did not cross the dev-user boundary"
  fi

  installer="$(awk '$1 == "download" { print $2; exit }' "$workdir/download.log")"
  [ -n "$installer" ] || fail "failed Codex verification did not record its temporary installer"
  [ ! -e "$installer" ] || fail "failed Codex command verification leaked its temporary installer"
}

test_codex_atomic_state_move_failure_retains_retry() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  make_fake_codex_installer "$workdir/install.sh"
  mkdir -p "$workdir/home" "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"

  if DEVBOX_TEST_CODEX_STATE_MOVE_FAIL=1 run_codex_step "$workdir"; then
    fail "failed Codex state transition unexpectedly succeeded"
  fi
  [ -e "$workdir/var/lib/devbox-runtime/codex-cli-required" ] \
    || fail "failed Codex state transition did not retain retry marker"
  [ ! -e "$workdir/var/lib/devbox-runtime/codex-cli-installed" ] \
    || fail "failed Codex state transition created a false success marker"
  grep -qxF \
    "mv -f $workdir/var/lib/devbox-runtime/codex-cli-required $workdir/var/lib/devbox-runtime/codex-cli-installed" \
    "$workdir/state.log" || fail "Codex state transition did not use the required atomic move"
}

test_codex_success_dominates_stale_retry_marker() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  make_fake_codex_installer "$workdir/install.sh"
  mkdir -p "$workdir/home" "$workdir/etc/devbox" "$workdir/var/lib/devbox-runtime"
  : > "$workdir/etc/devbox/runtime-bucket"
  : > "$workdir/var/lib/devbox-runtime/codex-cli-required"
  : > "$workdir/var/lib/devbox-runtime/codex-cli-installed"

  run_codex_step "$workdir"
  [ ! -e "$workdir/var/lib/devbox-runtime/codex-cli-required" ] \
    || fail "durable Codex success did not clear stale retry marker"
  [ -e "$workdir/var/lib/devbox-runtime/codex-cli-installed" ] \
    || fail "durable Codex success marker disappeared"
  [ ! -e "$workdir/download.log" ] || fail "stale Codex retry marker triggered a download"
  [ ! -e "$workdir/install.log" ] || fail "stale Codex retry marker triggered an install"
  [ ! -e "$workdir/verify.log" ] || fail "stale Codex retry marker triggered verification"
}

test_codex_replacement_root_is_eligible_again() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  make_fake_codex_installer "$workdir/install.sh"
  mkdir -p "$workdir/home" "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"

  run_codex_step "$workdir"
  [ -x "$workdir/home/.local/bin/codex" ] || fail "initial root did not install Codex"

  rm -f \
    "$workdir/var/lib/devbox-runtime/codex-cli-required" \
    "$workdir/var/lib/devbox-runtime/codex-cli-installed"
  run_codex_step "$workdir"

  [ "$(wc -l < "$workdir/install.log")" -eq 2 ] \
    || fail "replacement root did not reinstall Codex into the preserved home"
  [ "$(wc -l < "$workdir/verify.log")" -eq 2 ] \
    || fail "replacement root did not reverify Codex"
  [ ! -e "$workdir/var/lib/devbox-runtime/codex-cli-required" ] \
    || fail "replacement root retained retry marker after success"
  [ -e "$workdir/var/lib/devbox-runtime/codex-cli-installed" ] \
    || fail "replacement root did not create success marker"
}

# Shared fixture for the update tests: a box that already carries Codex and
# the success marker that proves it, with the install-time logs cleared so a
# later assertion can only be satisfied by the converge under test.
seed_installed_codex() {
  local workdir="$1"

  make_fake_bin "$workdir/fake-bin"
  make_fake_codex_installer "$workdir/install.sh"
  mkdir -p "$workdir/home" "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"
  run_codex_step "$workdir" >/dev/null
  [ -x "$workdir/home/.local/bin/codex" ] || fail "fixture did not install Codex"
  rm -f "$workdir/update.log" "$workdir/prune.log"
}

# Codex only self-updates when a dev launches it, so an idle box would keep
# its install-time version forever. The marker has to follow the box, since
# it is the fleet's only drift trail.
test_codex_update_runs_as_dev_and_records_the_new_version() {
  local workdir marker
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  seed_installed_codex "$workdir"
  marker="$workdir/var/lib/devbox-runtime/codex-cli-installed"

  DEVBOX_TEST_CODEX_UPDATED_VERSION='codex-cli 9.9.9' \
    run_codex_step "$workdir" >/dev/null || fail "already-installed converge failed"

  [ -f "$workdir/update.log" ] || fail "already-installed converge did not run codex update"
  grep -qF "update user=$test_user" "$workdir/update.log" \
    || fail "codex update did not run as the dev user"
  grep -qF "home=$workdir/home" "$workdir/update.log" \
    || fail "codex update did not run with the dev HOME"
  grep -qF "cwd=$workdir/home" "$workdir/update.log" \
    || fail "codex update did not start from the dev home"
  grep -qF 'non_interactive=1' "$workdir/update.log" \
    || fail "codex update did not run non-interactively"
  grep -qF 'codex-cli 9.9.9' "$marker" \
    || fail "marker does not record the post-update version"
  [ ! -e "$workdir/var/lib/devbox-runtime/codex-cli-required" ] \
    || fail "recording the new version left the retry marker behind"

  # A converge that changes nothing must not reset installed=, or the drift
  # trail is destroyed every eight hours.
  touch -d '2020-01-01T00:00:00Z' "$marker"
  DEVBOX_TEST_CODEX_UPDATED_VERSION='codex-cli 9.9.9' \
    run_codex_step "$workdir" >/dev/null || fail "second already-installed converge failed"
  [ "$(date -u -d "@$(stat -c %Y "$marker")" +%Y)" = 2020 ] \
    || fail "marker was rewritten even though the version did not change"
}

# A vendor outage must not fail the converge, because a failed converge pages
# the fleet — and the box is still perfectly usable on the version it has.
test_codex_update_failure_is_not_fatal() {
  local workdir marker err
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  seed_installed_codex "$workdir"
  marker="$workdir/var/lib/devbox-runtime/codex-cli-installed"

  if ! err="$(DEVBOX_TEST_CODEX_UPDATE_FAIL=1 run_codex_step "$workdir" 2>&1 >/dev/null)"; then
    fail "a failed codex update aborted the converge"
  fi
  grep -qF 'WARN: codex-cli: update failed' <<<"$err" \
    || fail "a failed codex update did not warn: $err"
  [ -f "$marker" ] || fail "a failed codex update dropped the success marker"
}

# `codex update` re-runs the standalone installer and never deletes what it
# replaces; a real box reached 12 releases / 3.8G this way and this fleet has
# already lost a devbox to a full disk.
test_codex_update_prunes_superseded_releases() {
  local workdir standalone
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  seed_installed_codex "$workdir"
  standalone="$workdir/home/.codex/packages/standalone"

  mkdir -p "$standalone/releases/a" "$standalone/releases/b" "$standalone/releases/c"
  : > "$standalone/install.lock"
  : > "$standalone/auto-update-version"
  ln -s "$standalone/releases/b" "$standalone/current"

  run_codex_step "$workdir" >/dev/null || fail "already-installed converge failed"

  [ -d "$standalone/releases/b" ] || fail "pruning deleted the current release"
  [ ! -e "$standalone/releases/a" ] || fail "superseded release a survived pruning"
  [ ! -e "$standalone/releases/c" ] || fail "superseded release c survived pruning"
  [ -L "$standalone/current" ] || fail "pruning removed the current symlink"
  [ -f "$standalone/install.lock" ] || fail "pruning removed install.lock"
  [ -f "$standalone/auto-update-version" ] || fail "pruning removed auto-update-version"
  grep -qF "prune $standalone/releases/a" "$workdir/prune.log" \
    || fail "release pruning did not go through the dev user"
}

# An unrecognised layout is skipped, never guessed at: deleting the wrong
# directory here costs the dev their working Codex.
test_codex_prune_skips_an_unrecognised_layout() {
  local workdir standalone err
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  seed_installed_codex "$workdir"
  standalone="$workdir/home/.codex/packages/standalone"

  mkdir -p "$standalone/releases/a" "$standalone/releases/b" "$standalone/releases/c"

  err="$(run_codex_step "$workdir" 2>&1 >/dev/null)" \
    || fail "a missing current symlink failed the converge"
  grep -qF 'WARN: codex-cli:' <<<"$err" \
    || fail "an unresolvable current did not warn: $err"
  [ -d "$standalone/releases/a" ] && [ -d "$standalone/releases/b" ] \
    && [ -d "$standalone/releases/c" ] \
    || fail "a missing current symlink still deleted releases"
  [ ! -e "$workdir/prune.log" ] || fail "a missing current symlink still ran rm"

  mkdir -p "$workdir/home/elsewhere"
  ln -s "$workdir/home/elsewhere" "$standalone/current"
  err="$(run_codex_step "$workdir" 2>&1 >/dev/null)" \
    || fail "a current pointing outside releases failed the converge"
  grep -qF 'WARN: codex-cli:' <<<"$err" \
    || fail "a current outside releases did not warn: $err"
  [ -d "$standalone/releases/a" ] && [ -d "$standalone/releases/b" ] \
    && [ -d "$standalone/releases/c" ] \
    || fail "a current outside releases still deleted releases"
  [ ! -e "$workdir/prune.log" ] || fail "a current outside releases still ran rm"
}

# The hard case: ~/.local/bin/codex resolves through current/, but a session
# started before an update keeps EXECUTING from the release it was launched
# in and spawns its helpers (rg, bwrap, codex-code-mode-host) relative to
# that directory. Pruning it would ENOENT the dev's next tool call mid-task.
test_codex_prune_spares_a_release_a_live_process_runs_from() {
  local workdir standalone releases err
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  seed_installed_codex "$workdir"
  standalone="$workdir/home/.codex/packages/standalone"

  mkdir -p "$standalone/releases/a/bin" "$standalone/releases/b" "$standalone/releases/c"
  ln -s "$standalone/releases/b" "$standalone/current"
  releases="$(readlink -f "$standalone/releases")"

  # A live process executing out of release a, as /proc reports it.
  mkdir -p "$workdir/proc/4242"
  ln -s "$releases/a/bin/codex" "$workdir/proc/4242/exe"

  err="$(run_codex_step "$workdir" 2>&1 >/dev/null)" || fail "already-installed converge failed"

  [ -d "$standalone/releases/a" ] \
    || fail "pruning deleted a release a live process is running from"
  [ -d "$standalone/releases/b" ] || fail "pruning deleted the current release"
  [ ! -e "$standalone/releases/c" ] || fail "an idle superseded release survived pruning"
  grep -qF "$releases/a is still in use" <<<"$err" \
    || fail "the skipped in-use release was not named: $err"
}

# current may point at an alias rather than at a canonical release directory.
# The alias compares unequal to the canonical target, so a delete here would
# leave current dangling and the box with no Codex.
test_codex_prune_never_deletes_a_symlink_entry() {
  local workdir standalone
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  seed_installed_codex "$workdir"
  standalone="$workdir/home/.codex/packages/standalone"

  mkdir -p "$standalone/releases/real" "$standalone/releases/c"
  ln -s "$standalone/releases/real" "$standalone/releases/alias"
  ln -s "$standalone/releases/alias" "$standalone/current"

  run_codex_step "$workdir" >/dev/null || fail "already-installed converge failed"

  [ -L "$standalone/releases/alias" ] || fail "pruning deleted an alias entry"
  [ -d "$standalone/releases/real" ] \
    || fail "pruning deleted the release the alias resolves to"
  [ ! -e "$standalone/releases/c" ] || fail "superseded release c survived pruning"
}

# releases/ may itself be a symlink out of the dev home; the parent check
# alone would still pass and turn the loop into an rm -rf of arbitrary
# top-level directories.
test_codex_prune_refuses_releases_outside_the_dev_home() {
  local workdir standalone outside err
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  seed_installed_codex "$workdir"
  standalone="$workdir/home/.codex/packages/standalone"
  outside="$workdir/outside-releases"

  mkdir -p "$outside/a" "$outside/b" "$outside/c"
  mkdir -p "$standalone"
  ln -s "$outside" "$standalone/releases"
  ln -s "$outside/b" "$standalone/current"

  err="$(run_codex_step "$workdir" 2>&1 >/dev/null)" \
    || fail "a releases directory outside the dev home failed the converge"
  grep -qF "resolves outside $workdir/home" <<<"$err" \
    || fail "pruning outside the dev home was not refused: $err"
  [ -d "$outside/a" ] && [ -d "$outside/b" ] && [ -d "$outside/c" ] \
    || fail "pruning deleted directories outside the dev home"
  [ ! -e "$workdir/prune.log" ] || fail "pruning outside the dev home still ran rm"
}

# A failed update replaced nothing, so nothing is superseded: pruning on that
# path could only delete a release that is still the live one.
test_codex_prune_does_not_run_when_the_update_fails() {
  local workdir standalone
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  seed_installed_codex "$workdir"
  standalone="$workdir/home/.codex/packages/standalone"

  mkdir -p "$standalone/releases/a" "$standalone/releases/b"
  ln -s "$standalone/releases/b" "$standalone/current"

  DEVBOX_TEST_CODEX_UPDATE_FAIL=1 run_codex_step "$workdir" >/dev/null 2>&1 \
    || fail "a failed codex update aborted the converge"
  [ -d "$standalone/releases/a" ] && [ -d "$standalone/releases/b" ] \
    || fail "a failed update still pruned releases"
  [ ! -e "$workdir/prune.log" ] || fail "a failed update still ran rm"
}

# The update hangs off the already-installed gate: a box that never opted in
# must not grow a Codex, and a fresh install is already latest.
test_codex_update_is_skipped_when_codex_is_not_installed() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  make_fake_codex_installer "$workdir/install.sh"
  mkdir -p "$workdir/home" "$workdir/etc/devbox"

  run_codex_step "$workdir" >/dev/null
  [ ! -e "$workdir/update.log" ] || fail "codex update ran on a box without Codex"

  : > "$workdir/etc/devbox/runtime-bucket"
  run_codex_step "$workdir" >/dev/null
  [ -x "$workdir/home/.local/bin/codex" ] || fail "bootstrap did not install Codex"
  [ ! -e "$workdir/update.log" ] || fail "a fresh install re-ran the vendor updater"
}

test_vscode_new_gcp_bootstrap_and_post_success_noop() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"

  run_vscode_step "$workdir"

  grep -qF 'apt-get -o DPkg::Lock::Timeout=300 install -y code' "$workdir/commands.log" \
    || fail "new GCP bootstrap did not install VS Code"
  grep -qF 'https://packages.microsoft.com/repos/code' "$workdir/etc/apt/sources.list.d/vscode.sources" \
    || fail "VS Code source does not use the Microsoft repository"
  grep -qF 'Signed-By: '"$workdir/etc/apt/keyrings/microsoft.gpg" \
    "$workdir/etc/apt/sources.list.d/vscode.sources" \
    || fail "VS Code source does not use the Microsoft signing key"
  grep -qxF 'code --version' "$workdir/vscode.log" \
    || fail "VS Code version was not verified"
  grep -qxF 'code serve-web --help' "$workdir/vscode.log" \
    || fail "VS Code serve-web support was not verified"
  grep -qxF "verify -u $test_user -H env HOME=$workdir/home $workdir/fake-bin/code --version" \
    "$workdir/vscode-verify.log" \
    || fail "VS Code version verification did not run as the dev user"
  grep -qxF "verify -u $test_user -H env HOME=$workdir/home $workdir/fake-bin/code serve-web --help" \
    "$workdir/vscode-verify.log" \
    || fail "VS Code serve-web verification did not run as the dev user"
  [ -x "$workdir/usr/local/bin/devbox-vscode" ] \
    || fail "successful VS Code install did not create devbox-vscode"
  run_vscode_launcher "$workdir"
  mapfile -t launcher_lines < "$workdir/launcher.log"
  [ "${#launcher_lines[@]}" -eq 2 ] \
    || fail "devbox-vscode did not emit exactly the expected launcher commands"
  [ "${launcher_lines[0]}" = 'tailscale serve --yes --bg 8000' ] \
    || fail "devbox-vscode did not enable Tailscale Serve"
  [ "${launcher_lines[1]}" = 'code serve-web --host 127.0.0.1 --without-connection-token --port 8000' ] \
    || fail "devbox-vscode did not run the loopback VS Code server"
  [ -e "$workdir/var/lib/devbox-runtime/vscode-installed" ] \
    || fail "successful VS Code install did not create success marker"
  [ ! -e "$workdir/var/lib/devbox-runtime/vscode-required" ] \
    || fail "successful VS Code install did not clear retry marker"

  mkdir -p "$workdir/var/lib/devbox-bootstrap"
  : > "$workdir/var/lib/devbox-bootstrap/complete"
  run_vscode_step "$workdir"
  [ "$(grep -cF 'install -y code' "$workdir/commands.log")" -eq 1 ] \
    || fail "VS Code installed more than once after success"
}

test_vscode_skips_existing_gcp_and_aws() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/etc/devbox" "$workdir/var/lib/devbox-bootstrap"
  : > "$workdir/etc/devbox/runtime-bucket"
  : > "$workdir/var/lib/devbox-bootstrap/complete"

  run_vscode_step "$workdir"
  [ ! -e "$workdir/commands.log" ] || fail "existing GCP box installed VS Code"
  [ ! -e "$workdir/var/lib/devbox-runtime/vscode-required" ] \
    || fail "existing GCP box armed VS Code provisioning"
  [ ! -e "$workdir/usr/local/bin/devbox-vscode" ] \
    || fail "ineligible devbox received devbox-vscode"

  rm -f "$workdir/etc/devbox/runtime-bucket" "$workdir/var/lib/devbox-bootstrap/complete"
  run_vscode_step "$workdir"
  [ ! -e "$workdir/commands.log" ] || fail "AWS box installed VS Code"
  [ ! -e "$workdir/var/lib/devbox-runtime/vscode-required" ] \
    || fail "AWS box armed VS Code provisioning"
  [ ! -e "$workdir/usr/local/bin/devbox-vscode" ] \
    || fail "ineligible devbox received devbox-vscode"
}

test_vscode_failure_marker_retries_after_bootstrap() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"

  if DEVBOX_TEST_VSCODE_APT_FAIL=1 run_vscode_step "$workdir"; then
    fail "failed VS Code package install unexpectedly succeeded"
  fi
  [ -e "$workdir/var/lib/devbox-runtime/vscode-required" ] \
    || fail "failed VS Code package install did not retain retry marker"
  [ ! -e "$workdir/var/lib/devbox-runtime/vscode-installed" ] \
    || fail "failed VS Code package install created a false success marker"

  mkdir -p "$workdir/var/lib/devbox-bootstrap"
  : > "$workdir/var/lib/devbox-bootstrap/complete"
  run_vscode_step "$workdir"
  [ -e "$workdir/var/lib/devbox-runtime/vscode-installed" ] \
    || fail "VS Code retry did not create success marker"
  [ ! -e "$workdir/var/lib/devbox-runtime/vscode-required" ] \
    || fail "successful VS Code retry did not clear retry marker"
  [ "$(grep -cF 'install -y code' "$workdir/commands.log")" -eq 2 ] \
    || fail "VS Code retry did not rerun package installation"
}

test_vscode_launcher_install_failure_keeps_marker_and_cleans_tmp() {
  local workdir
  local launcher_tmp
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"

  if DEVBOX_TEST_VSCODE_LAUNCHER_INSTALL_FAIL=1 run_vscode_step "$workdir"; then
    fail "failed VS Code launcher install unexpectedly succeeded"
  fi
  [ -e "$workdir/var/lib/devbox-runtime/vscode-required" ] \
    || fail "failed VS Code launcher install did not retain retry marker"
  [ ! -e "$workdir/var/lib/devbox-runtime/vscode-installed" ] \
    || fail "failed VS Code launcher install created a false success marker"
  [ ! -e "$workdir/usr/local/bin/devbox-vscode" ] \
    || fail "failed VS Code launcher install created the launcher"
  launcher_tmp="$(awk '$1 == "install" { print $2; exit }' "$workdir/vscode-install.log")"
  [ -n "$launcher_tmp" ] || fail "failed VS Code launcher install did not log its temporary source"
  [ ! -e "$launcher_tmp" ] || fail "failed VS Code launcher install leaked its temporary source"

  mkdir -p "$workdir/var/lib/devbox-bootstrap"
  : > "$workdir/var/lib/devbox-bootstrap/complete"
  run_vscode_step "$workdir"
  [ -e "$workdir/var/lib/devbox-runtime/vscode-installed" ] \
    || fail "successful VS Code launcher retry did not create success marker"
  [ ! -e "$workdir/var/lib/devbox-runtime/vscode-required" ] \
    || fail "successful VS Code launcher retry did not clear retry marker"
  [ -x "$workdir/usr/local/bin/devbox-vscode" ] \
    || fail "successful VS Code launcher retry did not create the launcher"
}

test_vscode_success_marker_repairs_missing_launcher() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"

  run_vscode_step "$workdir"
  [ -x "$workdir/usr/local/bin/devbox-vscode" ] \
    || fail "initial VS Code install did not create devbox-vscode"

  rm -f "$workdir/usr/local/bin/devbox-vscode"
  : > "$workdir/var/lib/devbox-runtime/vscode-required"
  mkdir -p "$workdir/var/lib/devbox-bootstrap"
  : > "$workdir/var/lib/devbox-bootstrap/complete"

  run_vscode_step "$workdir"
  [ -x "$workdir/usr/local/bin/devbox-vscode" ] \
    || fail "durable VS Code success did not repair the launcher"
  [ ! -e "$workdir/var/lib/devbox-runtime/vscode-required" ] \
    || fail "durable VS Code success did not clear stale retry marker"
  [ "$(grep -cF 'install -y code' "$workdir/commands.log")" -eq 1 ] \
    || fail "durable VS Code success reran package installation while repairing the launcher"
}

test_vscode_launcher_stops_when_tailscale_serve_fails() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"

  run_vscode_step "$workdir"
  [ -x "$workdir/usr/local/bin/devbox-vscode" ] \
    || fail "successful VS Code install did not create devbox-vscode"

  rm -f "$workdir/launcher.log"
  if DEVBOX_TEST_TAILSCALE_SERVE_FAIL=1 run_vscode_launcher "$workdir"; then
    fail "devbox-vscode succeeded even though Tailscale Serve failed"
  fi
  if [ -e "$workdir/launcher.log" ] \
      && grep -qF 'code serve-web --host 127.0.0.1 --without-connection-token --port 8000' \
        "$workdir/launcher.log"; then
    fail "devbox-vscode ran the loopback VS Code server after Tailscale Serve failed"
  fi
}

test_paseo_new_gcp_bootstrap_installs_pinned_tarball_and_writes_tailnet_config() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/home" "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"

  run_paseo_step "$workdir"

  grep -q '^download https://registry.npmjs.org/@getpaseo/cli/-/cli-0.1.107.tgz ' \
    "$workdir/paseo-download.log" \
    || fail "new GCP bootstrap did not fetch the pinned Paseo tarball from the registry"
  grep -Eq '^npm install -g [^ ]+/paseo-cli\.tgz$' "$workdir/commands.log" \
    || fail "new GCP bootstrap did not install Paseo from the verified local tarball"
  grep -Eq \
    "^install -u $test_user -H env HOME=$workdir/home NPM_CONFIG_PREFIX=$workdir/home/.local/share/paseo/npm $workdir/fake-bin/npm install -g [^ ]+/paseo-cli\.tgz$" \
    "$workdir/paseo-install-boundary.log" \
    || fail "Paseo npm install did not cross the dev-user prefix boundary"
  grep -qxF \
    "verify -u $test_user -H env HOME=$workdir/home NPM_CONFIG_PREFIX=$workdir/home/.local/share/paseo/npm $workdir/home/.local/bin/paseo --version" \
    "$workdir/paseo-verify.log" \
    || fail "Paseo command verification did not cross the dev-user boundary"
  awk -v dest="$workdir/home/.local/bin/paseo" -v u="$test_user" '
    $1 == "install" && $2 == "-o" && $3 == u &&
      $4 == "-g" && $5 == u && $6 == "-m" && $7 == "0755" &&
      $NF == dest { found = 1 }
    END { exit !found }
  ' "$workdir/paseo-launcher-install.log" \
    || fail "Paseo user launcher was not installed as dev"
  awk -v dest="$workdir/usr/local/bin/paseo" '
    $1 == "install" && $2 == "-m" && $3 == "0755" && $NF == dest { found = 1 }
    END { exit !found }
  ' "$workdir/paseo-launcher-install.log" \
    || fail "Paseo system fallback launcher was not installed"
  [ -x "$workdir/home/.local/bin/paseo" ] \
    || fail "Paseo provisioning did not create the user launcher"
  [ -x "$workdir/usr/local/bin/paseo" ] \
    || fail "Paseo provisioning did not create the system fallback launcher"
  [ -x "$workdir/home/.local/share/paseo/npm/bin/paseo" ] \
    || fail "Paseo provisioning did not create the user-owned command"
  [ -d "$workdir/home/.local/share/paseo/npm/lib/node_modules/@getpaseo/cli" ] \
    || fail "Paseo provisioning did not create the user-owned package"
  [ "$(stat -c '%U:%G' "$workdir/home/.local/share/paseo/npm")" = "$test_user:$test_user" ] \
    || fail "Paseo npm prefix is not owned by dev"
  [ "$(stat -c '%U:%G' "$workdir/home/.local/share/paseo/npm/bin/paseo")" = "$test_user:$test_user" ] \
    || fail "Paseo user command is not owned by dev"
  [ "$(stat -c '%U:%G' "$workdir/home/.local/share/paseo/npm/lib/node_modules/@getpaseo/cli")" = "$test_user:$test_user" ] \
    || fail "Paseo package is not owned by dev"
  [ "$(stat -c '%U:%G' "$workdir/home/.local/bin/paseo")" = "$test_user:$test_user" ] \
    || fail "Paseo user launcher is not owned by dev"
  [ ! -e "$workdir/home/.npmrc" ] \
    || fail "Paseo provisioning changed the dev user's general npm prefix"
  [ ! -e "$workdir/paseo-runtime.log" ] \
    || fail "Paseo provisioning invoked a runtime command instead of only --version"
  if NPM_CONFIG_PREFIX='' DEVBOX_TEST_PASEO_RUNTIME_LOG="$workdir/paseo-runtime.log" \
      "$workdir/home/.local/bin/paseo" daemon status; then
    fail "fake Paseo runtime command unexpectedly succeeded"
  elif [ "$?" -ne 53 ]; then
    fail "Paseo launcher did not preserve the user command's exit status"
  fi
  grep -qxF \
    "prefix=$workdir/home/.local/share/paseo/npm paseo daemon status" \
    "$workdir/paseo-runtime.log" \
    || fail "Paseo launcher did not inject the self-update npm prefix"
  mkdir -p "$workdir/home/.nvm/versions/node/v22.22.2/bin"
  printf '# old NVM Paseo\n' > "$workdir/home/.nvm/versions/node/v22.22.2/bin/paseo"
  chmod 0755 "$workdir/home/.nvm/versions/node/v22.22.2/bin/paseo"
  [ "$(PATH="$workdir/home/.local/bin:$workdir/home/.nvm/versions/node/v22.22.2/bin:$workdir/usr/local/bin:$PATH" command -v paseo)" \
      = "$workdir/home/.local/bin/paseo" ] \
    || fail "Paseo user launcher did not take precedence over an existing NVM install"
  [ -e "$workdir/var/lib/devbox-runtime/paseo-installed" ] \
    || fail "successful Paseo provisioning did not create the success marker"
  [ ! -e "$workdir/var/lib/devbox-runtime/paseo-required" ] \
    || fail "successful Paseo provisioning retained the retry marker"

  jq -e '
    .version == 1 and
    .daemon.listen == "100.64.10.20:6767" and
    .daemon.hostnames == [
      "alice-devbox",
      "alice-devbox.example-tailnet.ts.net"
    ] and
    .daemon.cors.allowedOrigins == [
      "https://app.paseo.sh",
      "http://100.64.10.20:6767",
      "http://alice-devbox:6767",
      "http://alice-devbox.example-tailnet.ts.net:6767"
    ] and
    .daemon.relay.enabled == false and
    .features.webUi.enabled == false and
    (.daemon.auth | not)
  ' "$workdir/home/.paseo/config.json" >/dev/null \
    || fail "Paseo config did not enforce the approved Tailscale-only settings"
  [ "$(stat -c '%a' "$workdir/home/.paseo")" = 700 ] \
    || fail "Paseo home directory mode is not 0700"
  [ "$(stat -c '%a' "$workdir/home/.paseo/config.json")" = 600 ] \
    || fail "Paseo config mode is not 0600"
  [ "$(stat -c '%U:%G' "$workdir/home/.paseo")" = "$test_user:$test_user" ] \
    || fail "Paseo home directory is not owned by dev"
  [ "$(stat -c '%U:%G' "$workdir/home/.paseo/config.json")" = "$test_user:$test_user" ] \
    || fail "Paseo config is not owned by dev"
}

test_paseo_tarball_download_failure_retains_retry_marker() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/home" "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"

  if DEVBOX_TEST_PASEO_DOWNLOAD_FAIL=1 run_paseo_step "$workdir" >/dev/null 2>&1; then
    fail "failed Paseo tarball download unexpectedly succeeded"
  fi
  [ -e "$workdir/var/lib/devbox-runtime/paseo-required" ] \
    || fail "failed Paseo tarball download did not retain retry marker"
  [ ! -e "$workdir/var/lib/devbox-runtime/paseo-installed" ] \
    || fail "failed Paseo tarball download created a false success marker"
  if [ -f "$workdir/commands.log" ] && grep -q 'npm install' "$workdir/commands.log"; then
    fail "npm install ran despite a failed Paseo tarball download"
  fi
}

test_paseo_tarball_sha_mismatch_retains_retry_marker() {
  local tarball workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/home" "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"

  if DEVBOX_PASEO_CLI_TARBALL_SHA256="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" \
      run_paseo_step "$workdir" >/dev/null 2>&1; then
    fail "Paseo install succeeded despite a tarball pin mismatch"
  fi
  [ -e "$workdir/var/lib/devbox-runtime/paseo-required" ] \
    || fail "Paseo tarball pin mismatch did not retain retry marker"
  [ ! -e "$workdir/var/lib/devbox-runtime/paseo-installed" ] \
    || fail "Paseo tarball pin mismatch created a false success marker"
  if [ -f "$workdir/commands.log" ] && grep -q 'npm install' "$workdir/commands.log"; then
    fail "npm touched an unverified Paseo tarball"
  fi
  tarball="$(awk '$1 == "download" { print $3; exit }' "$workdir/paseo-download.log")"
  [ -n "$tarball" ] || fail "Paseo tarball pin mismatch did not record the downloaded file"
  [ ! -e "$tarball" ] || fail "Paseo tarball pin mismatch leaked the unverified tarball"
}

test_paseo_pinned_version_mismatch_retains_retry_marker() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/home" "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"

  # The fake npm installs a paseo reporting 0.1.107; pin a different version.
  if DEVBOX_PASEO_CLI_VERSION=9.9.9 run_paseo_step "$workdir" >/dev/null 2>&1; then
    fail "Paseo install succeeded despite reporting a version other than the pin"
  fi
  [ -e "$workdir/var/lib/devbox-runtime/paseo-required" ] \
    || fail "Paseo version mismatch did not retain retry marker"
  [ ! -e "$workdir/var/lib/devbox-runtime/paseo-installed" ] \
    || fail "Paseo version mismatch created a false success marker"
}

test_paseo_success_reconciles_boot_enabled_daemon() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/etc/devbox" "$workdir/home/.paseo" "$workdir/usr/bin" \
    "$workdir/var/lib/devbox-bootstrap" "$workdir/var/lib/devbox-runtime"
  : > "$workdir/etc/devbox/runtime-bucket"
  : > "$workdir/var/lib/devbox-bootstrap/complete"
  : > "$workdir/var/lib/devbox-runtime/paseo-installed"
  printf '{}\n' > "$workdir/home/.paseo/config.json"
  cat > "$workdir/usr/bin/paseo" <<'EOF'
#!/usr/bin/env bash
printf 'paseo %s\n' "$*" >> "$DEVBOX_TEST_PASEO_RUNTIME_LOG"
case "$*" in
  "--version")
    printf '0.4.0\n'
    exit 0
    ;;
  "daemon status"|"daemon status --json")
    printf '{"localDaemon":"stopped"}\n'
    exit 0
    ;;
  "daemon start --foreground")
    exit 0
    ;;
  *)
    exit 2
    ;;
esac
EOF
  chmod 0755 "$workdir/usr/bin/paseo"

  run_paseo_step "$workdir"

  [ -x "$workdir/usr/local/bin/devbox-paseo-daemon" ] \
    || fail "Paseo daemon runner was not installed"
  [ -f "$workdir/etc/systemd/system/paseo.service" ] \
    || fail "Paseo systemd service was not installed"
  grep -qxF "RequiresMountsFor=$workdir/home" \
    "$workdir/etc/systemd/system/paseo.service" \
    || fail "Paseo service can start before the persistent home is mounted"
  grep -qxF "User=$test_user" "$workdir/etc/systemd/system/paseo.service" \
    || fail "Paseo service does not run as dev"
  grep -qxF \
    "Environment=PATH=$workdir/home/.local/bin:$workdir/home/.nvm/versions/node/v22.22.2/bin:$workdir/usr/local/bin:/usr/bin:/bin" \
    "$workdir/etc/systemd/system/paseo.service" \
    || fail "Paseo service cannot discover the devbox-managed agent commands"
  grep -qxF "ExecStart=$workdir/usr/local/bin/devbox-paseo-daemon" \
    "$workdir/etc/systemd/system/paseo.service" \
    || fail "Paseo service does not use the managed foreground runner"
  grep -qxF 'Restart=always' "$workdir/etc/systemd/system/paseo.service" \
    || fail "Paseo service will not recover after the daemon exits"
  grep -qxF 'KillMode=control-group' "$workdir/etc/systemd/system/paseo.service" \
    || fail "Paseo service will not stop the foreground daemon process group cleanly"
  grep -qxF 'WantedBy=multi-user.target' "$workdir/etc/systemd/system/paseo.service" \
    || fail "Paseo service is not attached to the boot target"
  grep -qxF 'systemctl daemon-reload' "$workdir/commands.log" \
    || fail "Paseo service install did not reload systemd"
  grep -qxF 'systemctl enable --now paseo.service' "$workdir/commands.log" \
    || fail "Paseo service was not enabled persistently and started"
  if command -v systemd-analyze >/dev/null 2>&1; then
    systemd-analyze verify "$workdir/etc/systemd/system/paseo.service" \
      || fail "Paseo systemd service failed systemd-analyze verification"
  fi

  if ! timeout 2 env DEVBOX_TEST_PASEO_RUNTIME_LOG="$workdir/paseo-runtime.log" \
      "$workdir/usr/local/bin/devbox-paseo-daemon"; then
    fail "Paseo daemon runner did not recognize a successful stopped status"
  fi
  grep -qxF 'paseo daemon status --json' "$workdir/paseo-runtime.log" \
    || fail "Paseo daemon runner did not inspect structured local daemon state"
  grep -qxF 'paseo daemon start --foreground' "$workdir/paseo-runtime.log" \
    || fail "Paseo daemon runner did not hand foreground supervision to systemd"
}

test_paseo_daemon_runner_preserves_then_takes_over_detached_daemon() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/etc/devbox" "$workdir/home/.paseo" "$workdir/usr/bin" \
    "$workdir/var/lib/devbox-bootstrap" "$workdir/var/lib/devbox-runtime"
  : > "$workdir/etc/devbox/runtime-bucket"
  : > "$workdir/var/lib/devbox-bootstrap/complete"
  : > "$workdir/var/lib/devbox-runtime/paseo-installed"
  printf '{}\n' > "$workdir/home/.paseo/config.json"
  cat > "$workdir/usr/bin/paseo" <<'EOF'
#!/usr/bin/env bash
printf 'paseo %s\n' "$*" >> "$DEVBOX_TEST_PASEO_RUNTIME_LOG"
case "$*" in
  "daemon status --json")
    count="$(cat "$DEVBOX_TEST_PASEO_STATUS_COUNT" 2>/dev/null || printf 0)"
    count=$((count + 1))
    printf '%s\n' "$count" > "$DEVBOX_TEST_PASEO_STATUS_COUNT"
    if [ "$count" -eq 1 ]; then
      printf '{"localDaemon":"running","pid":1234}\n'
    else
      printf '{"localDaemon":"stopped","pid":null}\n'
    fi
    ;;
  "--version")
    printf '0.4.0\n'
    ;;
  "daemon start --foreground")
    ;;
  *)
    exit 2
    ;;
esac
EOF
  cat > "$workdir/fake-bin/sleep" <<'EOF'
#!/bin/sh
exit 0
EOF
  chmod 0755 "$workdir/usr/bin/paseo" "$workdir/fake-bin/sleep"

  run_paseo_step "$workdir"
  DEVBOX_TEST_PASEO_RUNTIME_LOG="$workdir/paseo-runtime.log" \
    DEVBOX_TEST_PASEO_STATUS_COUNT="$workdir/paseo-status-count" \
    PATH="$workdir/fake-bin:$PATH" \
    "$workdir/usr/local/bin/devbox-paseo-daemon"

  [ "$(cat "$workdir/paseo-status-count")" -eq 2 ] \
    || fail "Paseo daemon runner did not wait for the detached daemon to exit"
  [ "$(grep -cxF 'paseo daemon status --json' "$workdir/paseo-runtime.log")" -eq 2 ] \
    || fail "Paseo daemon runner did not recheck detached daemon liveness"
  ! grep -qF 'paseo daemon stop' "$workdir/paseo-runtime.log" \
    || fail "Paseo daemon runner interrupted the existing detached daemon"
  tail -1 "$workdir/paseo-runtime.log" | grep -qxF 'paseo daemon start --foreground' \
    || fail "Paseo daemon runner did not take over after the detached daemon exited"
}

# Paseo 0.9.0 replaced `daemon start --foreground` with `daemon run`, and the
# in-app updater can move a box across that line after the pinned install.
test_paseo_daemon_runner_picks_foreground_command_by_version() {
  local workdir version expected
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/etc/devbox" "$workdir/home/.paseo" "$workdir/usr/bin" \
    "$workdir/var/lib/devbox-bootstrap" "$workdir/var/lib/devbox-runtime"
  : > "$workdir/etc/devbox/runtime-bucket"
  : > "$workdir/var/lib/devbox-bootstrap/complete"
  : > "$workdir/var/lib/devbox-runtime/paseo-installed"
  printf '{}\n' > "$workdir/home/.paseo/config.json"
  cat > "$workdir/usr/bin/paseo" <<'EOF'
#!/usr/bin/env bash
printf 'paseo %s\n' "$*" >> "$DEVBOX_TEST_PASEO_RUNTIME_LOG"
case "$*" in
  "--version")
    printf '%s\n' "$DEVBOX_TEST_PASEO_VERSION"
    ;;
  "daemon status --json")
    printf '{"localDaemon":"stopped"}\n'
    ;;
  "daemon run"|"daemon start --foreground")
    ;;
  *)
    exit 2
    ;;
esac
EOF
  chmod 0755 "$workdir/usr/bin/paseo"

  run_paseo_step "$workdir"

  while read -r version expected; do
    rm -f "$workdir/paseo-runtime.log"
    DEVBOX_TEST_PASEO_RUNTIME_LOG="$workdir/paseo-runtime.log" \
      DEVBOX_TEST_PASEO_VERSION="$version" \
      "$workdir/usr/local/bin/devbox-paseo-daemon"
    [ "$(tail -1 "$workdir/paseo-runtime.log")" = "paseo $expected" ] \
      || fail "Paseo $version daemon runner did not exec '$expected'"
    [ "$(grep -c '^paseo daemon \(run\|start\)' "$workdir/paseo-runtime.log")" -eq 1 ] \
      || fail "Paseo $version daemon runner tried more than one foreground command"
  done <<'EOF'
0.4.0 daemon start --foreground
0.8.0 daemon start --foreground
0.9.0 daemon run
0.10.3 daemon run
0.12.0 daemon run
EOF
}

test_paseo_daemon_reload_failure_is_retryable() {
  local workdir property
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/etc/devbox" "$workdir/home/.paseo" "$workdir/usr/bin" \
    "$workdir/var/lib/devbox-bootstrap" "$workdir/var/lib/devbox-runtime"
  : > "$workdir/etc/devbox/runtime-bucket"
  : > "$workdir/var/lib/devbox-bootstrap/complete"
  : > "$workdir/var/lib/devbox-runtime/paseo-installed"
  printf '{}\n' > "$workdir/home/.paseo/config.json"
  printf '#!/bin/sh\nexit 0\n' > "$workdir/usr/bin/paseo"
  chmod 0755 "$workdir/usr/bin/paseo"

  if DEVBOX_TEST_DAEMON_RELOAD_FAIL=1 run_paseo_step "$workdir"; then
    fail "Paseo daemon reconciliation succeeded after systemd rejected its unit"
  fi
  run_paseo_step "$workdir"

  [ "$(grep -cxF 'systemctl daemon-reload' "$workdir/commands.log")" -eq 2 ] \
    || fail "Paseo daemon reconciliation did not retry a failed systemd reload"
  grep -qxF 'systemctl enable --now paseo.service' "$workdir/commands.log" \
    || fail "Paseo daemon reconciliation did not enable the service after retry"

  : > "$workdir/commands.log"
  run_paseo_step "$workdir"
  if grep -Eq '^systemctl (daemon-reload|enable|restart|stop)' "$workdir/commands.log"; then
    fail "healthy Paseo must preserve its session without reloading systemd"
  fi

  # Unit was previously loaded, but a subsequent edit's reload failed.
  printf '# stale loaded unit\n' > "$workdir/etc/systemd/system/paseo.service.loaded"
  if DEVBOX_TEST_DAEMON_RELOAD_FAIL=1 run_paseo_step "$workdir"; then
    fail "pending unit reload failure must fail convergence"
  fi
  run_paseo_step "$workdir"
  [ "$(grep -cxF 'systemctl daemon-reload' "$workdir/commands.log")" -eq 2 ] \
    || fail "unchanged unit files must retry a previously failed reload"

  for property in LoadState NeedDaemonReload; do
    : > "$workdir/commands.log"
    if DEVBOX_TEST_SERVICE_QUERY_FAIL="$property" run_paseo_step "$workdir"; then
      fail "failed $property query must fail convergence"
    fi
    if grep -Eq '^systemctl (daemon-reload|enable|restart|stop)' "$workdir/commands.log"; then
      fail "failed state query must not mutate services"
    fi
  done
}

test_paseo_success_marker_leaves_preinstalled_box_alone() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/home/.paseo" "$workdir/usr/bin" \
    "$workdir/var/lib/devbox-bootstrap" "$workdir/var/lib/devbox-runtime"
  : > "$workdir/var/lib/devbox-bootstrap/complete"
  : > "$workdir/var/lib/devbox-runtime/paseo-installed"
  printf '{}\n' > "$workdir/home/.paseo/config.json"
  printf '#!/bin/sh\nexit 0\n' > "$workdir/usr/bin/paseo"
  chmod 0755 "$workdir/usr/bin/paseo"

  run_paseo_step "$workdir"

  [ ! -e "$workdir/commands.log" ] \
    || fail "success-marked box received Paseo service management"
  [ ! -e "$workdir/usr/local/bin/devbox-paseo-daemon" ] \
    || fail "success-marked AWS box received the Paseo daemon runner"
  [ ! -e "$workdir/etc/systemd/system/paseo.service" ] \
    || fail "success-marked AWS box received the Paseo systemd service"
}

test_paseo_existing_gcp_reconciles_daemon_without_reinstall_and_aws_skips() {
  local root_paseo workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/home" "$workdir/etc/devbox" "$workdir/usr/bin" \
    "$workdir/var/lib/devbox-bootstrap" "$workdir/var/lib/devbox-runtime"
  : > "$workdir/etc/devbox/runtime-bucket"
  : > "$workdir/var/lib/devbox-bootstrap/complete"
  : > "$workdir/var/lib/devbox-runtime/paseo-installed"
  : > "$workdir/var/lib/devbox-runtime/paseo-required"
  root_paseo="$workdir/usr/bin/paseo"
  printf '# existing root-owned Paseo\n' > "$root_paseo"
  chmod 0755 "$root_paseo"

  run_paseo_step "$workdir"
  ! grep -qF 'npm install' "$workdir/commands.log" \
    || fail "existing GCP box reinstalled Paseo"
  [ ! -e "$workdir/home/.paseo/config.json" ] || fail "existing GCP box configured Paseo"
  [ ! -e "$workdir/var/lib/devbox-runtime/paseo-required" ] \
    || fail "existing GCP success did not clear its stale retry marker"
  grep -qxF '# existing root-owned Paseo' "$root_paseo" \
    || fail "existing GCP success changed the root-owned Paseo command"
  [ ! -e "$workdir/usr/local/bin/paseo" ] \
    || fail "existing GCP success created the Paseo system fallback launcher"
  [ ! -e "$workdir/home/.local/bin/paseo" ] \
    || fail "existing GCP success created the Paseo user launcher"
  [ ! -e "$workdir/home/.local/share/paseo/npm" ] \
    || fail "existing GCP success created the user-owned Paseo prefix"

  rm -f "$workdir/etc/devbox/runtime-bucket" \
    "$workdir/var/lib/devbox-bootstrap/complete" \
    "$workdir/var/lib/devbox-runtime/paseo-installed" \
    "$workdir/commands.log"
  run_paseo_step "$workdir"
  [ ! -e "$workdir/commands.log" ] || fail "AWS box installed Paseo"
  [ ! -e "$workdir/home/.paseo/config.json" ] || fail "AWS box configured Paseo"
  [ ! -e "$workdir/var/lib/devbox-runtime/paseo-required" ] \
    || fail "AWS box armed Paseo provisioning"
}

test_paseo_failure_marker_retries_after_bootstrap() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/home" "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"

  if DEVBOX_TEST_PASEO_INSTALL_FAIL=1 run_paseo_step "$workdir"; then
    fail "failed Paseo npm install unexpectedly succeeded"
  fi
  [ -e "$workdir/var/lib/devbox-runtime/paseo-required" ] \
    || fail "failed Paseo install did not retain its retry marker"
  [ ! -e "$workdir/var/lib/devbox-runtime/paseo-installed" ] \
    || fail "failed Paseo install created a false success marker"
  [ ! -e "$workdir/home/.paseo/config.json" ] \
    || fail "failed Paseo install wrote configuration"

  mkdir -p "$workdir/var/lib/devbox-bootstrap"
  : > "$workdir/var/lib/devbox-bootstrap/complete"
  run_paseo_step "$workdir"
  [ -e "$workdir/var/lib/devbox-runtime/paseo-installed" ] \
    || fail "Paseo retry after bootstrap did not create a success marker"
  [ "$(grep -cE '^npm install -g [^ ]+/paseo-cli\.tgz$' "$workdir/commands.log")" -eq 2 ] \
    || fail "Paseo retry did not install the pinned tarball again"
}

test_paseo_tailscale_failure_retains_retry_marker() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/home" "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"

  if DEVBOX_TEST_PASEO_TAILSCALE_STATUS_FAIL=1 run_paseo_step "$workdir"; then
    fail "Paseo provisioning succeeded without a Tailscale identity"
  fi
  [ -e "$workdir/var/lib/devbox-runtime/paseo-required" ] \
    || fail "Tailscale failure did not retain the Paseo retry marker"
  [ ! -e "$workdir/var/lib/devbox-runtime/paseo-installed" ] \
    || fail "Tailscale failure created a false Paseo success marker"
  [ ! -e "$workdir/home/.paseo/config.json" ] \
    || fail "Tailscale failure wrote a Paseo config"
}

test_paseo_verification_failure_retains_retry_marker() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/home" "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"

  if DEVBOX_TEST_PASEO_VERIFY_FAIL=1 run_paseo_step "$workdir"; then
    fail "Paseo provisioning succeeded after command verification failed"
  fi
  [ -e "$workdir/var/lib/devbox-runtime/paseo-required" ] \
    || fail "verification failure did not retain the Paseo retry marker"
  [ ! -e "$workdir/var/lib/devbox-runtime/paseo-installed" ] \
    || fail "verification failure created a false Paseo success marker"
  [ ! -e "$workdir/tailscale.log" ] \
    || fail "Paseo provisioning queried Tailscale after verification failed"
}

test_paseo_invalid_existing_config_retains_retry_marker() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/home/.paseo" "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"
  printf '{not-json\n' > "$workdir/home/.paseo/config.json"

  if run_paseo_step "$workdir"; then
    fail "Paseo provisioning overwrote an invalid existing config"
  fi
  [ -e "$workdir/var/lib/devbox-runtime/paseo-required" ] \
    || fail "invalid config did not retain the Paseo retry marker"
  [ ! -e "$workdir/var/lib/devbox-runtime/paseo-installed" ] \
    || fail "invalid config created a false Paseo success marker"
  grep -qxF '{not-json' "$workdir/home/.paseo/config.json" \
    || fail "Paseo provisioning mutated an invalid existing config"
  if find "$workdir/home/.paseo" -maxdepth 1 -name '.config.*' -print -quit | grep -q .; then
    fail "Paseo config failure leaked a temporary file"
  fi
}

test_paseo_merge_preserves_unmanaged_settings_and_success_is_noop() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/home/.paseo" "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"
  cat > "$workdir/home/.paseo/config.json" <<'EOF'
{
  "version": 1,
  "daemon": {
    "listen": "0.0.0.0:9999",
    "mcp": {"enabled": false},
    "relay": {"enabled": true, "endpoint": "relay.invalid:443"}
  },
  "features": {
    "webUi": {"enabled": true, "distDir": "custom-web"}
  },
  "worktrees": {"root": "/data/worktrees"}
}
EOF

  run_paseo_step "$workdir"

  jq -e '
    .daemon.mcp.enabled == false and
    .daemon.relay == {"enabled": false, "endpoint": "relay.invalid:443"} and
    .features.webUi == {"enabled": false, "distDir": "custom-web"} and
    .worktrees.root == "/data/worktrees" and
    .daemon.listen == "100.64.10.20:6767"
  ' "$workdir/home/.paseo/config.json" >/dev/null \
    || fail "Paseo config merge lost unmanaged settings or retained unsafe settings"

  run_paseo_step "$workdir"
  [ "$(grep -cE '^npm install -g [^ ]+/paseo-cli\.tgz$' "$workdir/commands.log")" -eq 1 ] \
    || fail "successful Paseo provisioning upgraded during later convergence"
  [ "$(wc -l < "$workdir/paseo-verify.log")" -eq 1 ] \
    || fail "successful Paseo provisioning reverified during later convergence"
  [ ! -e "$workdir/var/lib/devbox-runtime/paseo-required" ] \
    || fail "durable Paseo success rearmed the retry marker"
}

test_paseo_atomic_state_failure_retains_retry_marker() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/home" "$workdir/etc/devbox"
  : > "$workdir/etc/devbox/runtime-bucket"

  if DEVBOX_TEST_PASEO_STATE_MOVE_FAIL=1 run_paseo_step "$workdir"; then
    fail "failed Paseo state transition unexpectedly succeeded"
  fi
  [ -e "$workdir/var/lib/devbox-runtime/paseo-required" ] \
    || fail "failed Paseo state transition did not retain its retry marker"
  [ ! -e "$workdir/var/lib/devbox-runtime/paseo-installed" ] \
    || fail "failed Paseo state transition created a false success marker"
}

test_tmux_plugins_clones_pins_and_appends_block() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/home"
  printf 'set -g mouse on\nset -g status-right "#h"\n' > "$workdir/home/.tmux.conf"

  run_tmux_plugins_step "$workdir"

  grep -qF "git init -q $workdir/opt/tmux-plugins/tmux-resurrect" "$workdir/git.log" \
    || fail "tmux-resurrect was not initialized"
  grep -qF "remote add origin https://github.com/tmux-plugins/tmux-resurrect.git" "$workdir/git.log" \
    || fail "tmux-resurrect origin was not configured"
  grep -qF "fetch -q --depth 1 origin 1111111111111111111111111111111111111111" "$workdir/git.log" \
    || fail "tmux-resurrect pin was not fetched"
  grep -qF "remote add origin https://github.com/tmux-plugins/tmux-continuum.git" "$workdir/git.log" \
    || fail "tmux-continuum origin was not configured"
  [ "$(cat "$workdir/opt/tmux-plugins/tmux-resurrect/.git/FAKE_HEAD")" = 1111111111111111111111111111111111111111 ] \
    || fail "tmux-resurrect was not checked out at its pin"
  [ "$(cat "$workdir/opt/tmux-plugins/tmux-continuum/.git/FAKE_HEAD")" = 2222222222222222222222222222222222222222 ] \
    || fail "tmux-continuum was not checked out at its pin"

  head -n 2 "$workdir/home/.tmux.conf" \
    | diff - <(printf 'set -g mouse on\nset -g status-right "#h"\n') >/dev/null \
    || fail "existing tmux.conf content was not preserved"
  tail -n 6 "$workdir/home/.tmux.conf" \
    | diff - <(expected_tmux_plugins_block "$workdir/opt/tmux-plugins") >/dev/null \
    || fail "managed block was not appended verbatim at the end"
  [ "$(grep -cF '>>> devbox-managed: tmux plugins >>>' "$workdir/home/.tmux.conf")" -eq 1 ] \
    || fail "managed block should appear exactly once"
  [ ! -f "$workdir/tmux-reload.log" ] \
    || fail "live reload should not run without a tmux server socket"
}

test_tmux_plugins_steady_state_is_noop() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/home"
  seed_pinned_tmux_plugin_repos "$workdir"
  {
    printf 'set -g mouse on\n\n'
    expected_tmux_plugins_block "$workdir/opt/tmux-plugins"
  } > "$workdir/home/.tmux.conf"
  cp "$workdir/home/.tmux.conf" "$workdir/tmux.conf.orig"

  run_tmux_plugins_step "$workdir"

  if grep -Eq 'git (init|-C [^ ]+ (fetch|checkout|remote))' "$workdir/git.log"; then
    cat "$workdir/git.log" >&2
    fail "pinned repos should not be re-fetched or re-initialized"
  fi
  cmp -s "$workdir/home/.tmux.conf" "$workdir/tmux.conf.orig" \
    || fail "a current managed block should leave tmux.conf byte-identical"
  [ ! -f "$workdir/tmux-reload.log" ] \
    || fail "steady state should not reload the running tmux server"
}

test_tmux_plugins_rewrites_drifted_block_and_reloads_running_server() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/home"
  seed_pinned_tmux_plugin_repos "$workdir"
  {
    printf 'set -g mouse on\n\n'
    printf '# >>> devbox-managed: tmux plugins >>>\n'
    printf 'run-shell /stale/path/resurrect.tmux\n'
    printf '# <<< devbox-managed: tmux plugins <<<\n'
    printf 'set -g history-limit 9000\n'
  } > "$workdir/home/.tmux.conf"
  python3 -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' \
    "$workdir/tmux-socket"

  run_tmux_plugins_step "$workdir"

  grep -qF 'set -g mouse on' "$workdir/home/.tmux.conf" \
    || fail "user content before the block was lost"
  grep -qF 'set -g history-limit 9000' "$workdir/home/.tmux.conf" \
    || fail "user content after the old block was lost"
  ! grep -qF '/stale/path/resurrect.tmux' "$workdir/home/.tmux.conf" \
    || fail "drifted block content survived the rewrite"
  tail -n 6 "$workdir/home/.tmux.conf" \
    | diff - <(expected_tmux_plugins_block "$workdir/opt/tmux-plugins") >/dev/null \
    || fail "rewritten managed block did not land verbatim at the end"
  [ "$(grep -cF '>>> devbox-managed: tmux plugins >>>' "$workdir/home/.tmux.conf")" -eq 1 ] \
    || fail "managed block should appear exactly once after the rewrite"
  grep -qF "reload -u $test_user -H $workdir/fake-bin/tmux source-file $workdir/home/.tmux.conf" \
    "$workdir/tmux-reload.log" \
    || fail "running tmux server was not reloaded through the dev-user boundary"
}

test_tmux_plugins_skips_block_when_conf_missing() {
  local workdir out
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/home"

  out="$(run_tmux_plugins_step "$workdir")"

  grep -qF "fetch -q --depth 1 origin 1111111111111111111111111111111111111111" "$workdir/git.log" \
    || fail "plugins should still be cloned when tmux.conf is missing"
  [ ! -e "$workdir/home/.tmux.conf" ] \
    || fail "the concern must not create tmux.conf; bootstrap owns the baseline"
  grep -qF "missing" <<<"$out" \
    || fail "missing tmux.conf should be reported"
}

test_tmux_plugins_fetch_failure_fails_and_leaves_conf_alone() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN

  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/home"
  printf 'set -g mouse on\n' > "$workdir/home/.tmux.conf"

  if DEVBOX_TEST_GIT_FETCH_FAIL=1 run_tmux_plugins_step "$workdir" 2>/dev/null; then
    fail "a failed plugin fetch unexpectedly succeeded"
  fi
  ! grep -qF 'devbox-managed: tmux plugins' "$workdir/home/.tmux.conf" \
    || fail "the block must not be appended when the plugin clones are unverified"
}

extract_claude_contract() {
  local out="$1"
  {
    sed -n '/^claude_contract_version()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
    sed -n '/^claude_record_success()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
  } > "$out"
  grep -q '^claude_contract_version()' "$out" \
    || fail "could not extract claude_contract_version"
  grep -q '^claude_record_success()' "$out" \
    || fail "could not extract claude_record_success"
}

# Runs a single contract-helper call. DEV_USER defaults to the *test* user so
# the ownership clause is checkable without root, and the fake sudo passes the
# --version probe straight through. DEV_USER_OVERRIDE lets a test deliberately
# claim a different owner.
run_claude_contract() {
  local workdir="$1"
  local function_file="$workdir/claude-contract.sh"

  extract_claude_contract "$function_file"
  DEV_USER="${DEV_USER_OVERRIDE:-$(id -un)}" \
    DEV_HOME="$workdir/home" \
    CLAUDE_BIN="$workdir/home/.local/bin/claude" \
    CLAUDE_REQUIRED_FILE="$workdir/var/lib/devbox-runtime/claude-code-required" \
    CLAUDE_SUCCESS_FILE="$workdir/var/lib/devbox-runtime/claude-code-installed" \
    PATH="$workdir/fake-bin:$PATH" \
    bash -c 'set -euo pipefail; source "$1"; claude_contract_version' _ "$function_file"
}

# Writes a stub claude at $1 whose --version behaviour is chosen by $2:
#   ok      -> exits 0, prints a current version
#   minimum -> exits 0, prints the minimum Fable 5.1-compatible version
#   old     -> exits 0, prints the version immediately below the minimum
#   empty   -> exits 0, prints nothing
#   fail    -> exits 3
make_stub_claude() {
  local path="$1" mode="$2"
  mkdir -p "$(dirname "$path")"
  case "$mode" in
    ok)      printf '#!/bin/sh\nprintf "2.9.9 (Claude Code)\\n"\n' > "$path" ;;
    minimum) printf '#!/bin/sh\nprintf "2.1.255 (Claude Code)\\n"\n' > "$path" ;;
    old)     printf '#!/bin/sh\nprintf "2.1.254 (Claude Code)\\n"\n' > "$path" ;;
    empty)   printf '#!/bin/sh\nexit 0\n' > "$path" ;;
    fail)    printf '#!/bin/sh\nexit 3\n' > "$path" ;;
    *)     fail "unknown stub mode: $mode" ;;
  esac
  chmod 0755 "$path"
}

# Writes a stub claude that implements BOTH halves of the already-installed
# path: `update` logs the boundary it was called through and then switches
# what --version reports, so a test can tell the pre-update reading apart
# from the post-update one. DEVBOX_TEST_CLAUDE_UPDATE_FAIL simulates a vendor
# outage; DEVBOX_TEST_CLAUDE_BREAK_ON_UPDATE simulates an update that leaves
# a binary the contract rejects.
make_updating_stub_claude() {
  local path="$1"
  mkdir -p "$(dirname "$path")"
  cat > "$path" <<'EOF'
#!/bin/sh
state="${DEVBOX_TEST_CLAUDE_STUB_STATE:-/dev/null}"
case "${1:-}" in
  update)
    printf 'update user=%s home=%s cwd=%s\n' "$(id -un)" "${HOME:-unset}" "$PWD" \
      >> "${DEVBOX_TEST_CLAUDE_UPDATE_LOG:-/dev/null}"
    if [ "${DEVBOX_TEST_CLAUDE_UPDATE_FAIL:-0}" = 1 ]; then
      echo "claude: update failed" >&2
      exit 1
    fi
    if [ "${DEVBOX_TEST_CLAUDE_BREAK_ON_UPDATE:-0}" = 1 ]; then
      : > "$state.broken"
      printf 'Claude Code is up to date\n'
      exit 0
    fi
    if [ -n "${DEVBOX_TEST_CLAUDE_UPDATED_VERSION:-}" ]; then
      printf '%s\n' "$DEVBOX_TEST_CLAUDE_UPDATED_VERSION" > "$state"
    fi
    printf 'Claude Code is up to date\n'
    ;;
  --version)
    [ ! -f "$state.broken" ] || exit 3
    if [ -s "$state" ]; then
      cat "$state"
    else
      printf '%s\n' "${DEVBOX_TEST_CLAUDE_VERSION:-2.9.9 (Claude Code)}"
    fi
    ;;
  *)
    exit 2
    ;;
esac
EOF
  chmod 0755 "$path"
}

test_claude_contract_accepts_a_good_binary() {
  local workdir out
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  make_stub_claude "$workdir/home/.local/bin/claude" ok

  out="$(run_claude_contract "$workdir")" || fail "contract rejected a good binary"
  [ "$out" = "2.9.9 (Claude Code)" ] \
    || fail "contract did not print the version: $out"
}

test_claude_contract_accepts_the_fable_5_1_minimum_version() {
  local workdir out
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  make_stub_claude "$workdir/home/.local/bin/claude" minimum

  out="$(run_claude_contract "$workdir")" \
    || fail "contract rejected the minimum Fable 5.1-compatible Claude Code"
  [ "$out" = "2.1.255 (Claude Code)" ] \
    || fail "contract did not print the minimum compatible version: $out"
}

test_claude_contract_rejects_a_pre_fable_5_1_version() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  make_stub_claude "$workdir/home/.local/bin/claude" old

  if run_claude_contract "$workdir" >/dev/null 2>&1; then
    fail "contract accepted Claude Code older than Fable 5.1 requires"
  fi
}

test_claude_contract_rejects_a_directory() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/home/.local/bin/claude"

  if run_claude_contract "$workdir" >/dev/null 2>&1; then
    fail "contract accepted a directory at the claude path"
  fi
}

test_claude_contract_rejects_non_executable() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  make_stub_claude "$workdir/home/.local/bin/claude" ok
  chmod 0644 "$workdir/home/.local/bin/claude"

  if run_claude_contract "$workdir" >/dev/null 2>&1; then
    fail "contract accepted a non-executable claude"
  fi
}

test_claude_contract_rejects_wrong_owner() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  make_stub_claude "$workdir/home/.local/bin/claude" ok

  # Claim an owner the file is NOT owned by.
  if DEV_USER_OVERRIDE=nobody run_claude_contract "$workdir" >/dev/null 2>&1; then
    fail "contract accepted a claude owned by another user"
  fi
}

test_claude_contract_rejects_nonzero_version() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  make_stub_claude "$workdir/home/.local/bin/claude" fail

  if run_claude_contract "$workdir" >/dev/null 2>&1; then
    fail "contract accepted a claude whose --version exits non-zero"
  fi
}

# The clause an exit-status-only implementation silently fails.
test_claude_contract_rejects_empty_version() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  make_stub_claude "$workdir/home/.local/bin/claude" empty

  if run_claude_contract "$workdir" >/dev/null 2>&1; then
    fail "contract accepted a claude that exits 0 but prints no version"
  fi
}

test_claude_contract_rejects_missing_binary() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"

  if run_claude_contract "$workdir" >/dev/null 2>&1; then
    fail "contract accepted a missing claude"
  fi
}

extract_claude_step() {
  local out="$1"
  {
    sed -n '/^claude_contract_version()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
    sed -n '/^claude_record_success()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
    sed -n '/^remove_legacy_claude_installs()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
    sed -n '/^ensure_claude_code()/,/^}/p' "$repo_root/scripts/devbox-toolchain"
  } > "$out"
  grep -q '^ensure_claude_code()' "$out" || fail "could not extract ensure_claude_code"
  grep -q '^}' "$out" || fail "extracted ensure_claude_code is truncated"
}

# Fake https://claude.ai/install.sh. Logs the target it was given, then either
# fails or writes a working stub claude at CLAUDE_BIN.
make_fake_claude_installer() {
  local out="$1"
  cat > "$out" <<'EOF'
#!/bin/sh
set -eu
printf 'claude-install target=%s home=%s\n' "${1:-unset}" "${HOME:-unset}" \
  >> "$DEVBOX_TEST_LOG"
if [ "${DEVBOX_TEST_CLAUDE_INSTALL_FAIL:-0}" = 1 ]; then
  exit 42
fi
mkdir -p "$(dirname "$DEVBOX_TEST_CLAUDE_TARGET_BIN")"
cat > "$DEVBOX_TEST_CLAUDE_TARGET_BIN" <<'CLAUDE_EOF'
#!/bin/sh
printf '2.9.9 (Claude Code)\n'
CLAUDE_EOF
chmod 0755 "$DEVBOX_TEST_CLAUDE_TARGET_BIN"
EOF
}

# Workdir-scoped paths for the success marker and the two retired Claude
# installs, shared between run_claude_step (drives ensure_claude_code, which
# reaches the cleanup only after a fresh marker write) and run_claude_cleanup
# (calls remove_legacy_claude_installs directly, the only way to exercise it
# with the marker absent). Populates the caller's local `claude_legacy_env`
# array so both runners point remove_legacy_claude_installs at the same
# fixtures without duplicating the four assignments.
claude_legacy_env_vars() {
  local workdir="$1"
  claude_legacy_env=(
    "CLAUDE_SUCCESS_FILE=$workdir/var/lib/devbox-runtime/claude-code-installed"
    "CLAUDE_OLD_SYSTEM_BIN=$workdir/usr/bin/claude"
    "CLAUDE_OLD_NPM_DIR=$workdir/npm/@anthropic-ai/claude-code"
    "CLAUDE_NVM_ROOT=$workdir/home/.nvm/versions/node"
  )
}

run_claude_step() {
  local workdir="$1"
  local function_file="$workdir/ensure-claude.sh"
  local -a claude_legacy_env
  claude_legacy_env_vars "$workdir"

  mkdir -p "$workdir/home"
  extract_claude_step "$function_file"
  make_fake_claude_installer "$workdir/claude-install.sh"
  env \
    DEVBOX_TEST_LOG="$workdir/install.log" \
    DEVBOX_TEST_CODEX_INSTALLER_SOURCE="$workdir/claude-install.sh" \
    DEVBOX_TEST_CODEX_DOWNLOAD_LOG="$workdir/download.log" \
    DEVBOX_TEST_CODEX_DOWNLOAD_FAIL="${DEVBOX_TEST_CLAUDE_DOWNLOAD_FAIL:-0}" \
    DEVBOX_TEST_CLAUDE_INSTALL_FAIL="${DEVBOX_TEST_CLAUDE_INSTALL_FAIL:-0}" \
    DEVBOX_TEST_CLAUDE_TARGET_BIN="$workdir/home/.local/bin/claude" \
    DEVBOX_TEST_CLAUDE_UPDATE_LOG="$workdir/claude-update.log" \
    DEVBOX_TEST_CLAUDE_UPDATE_FAIL="${DEVBOX_TEST_CLAUDE_UPDATE_FAIL:-0}" \
    DEVBOX_TEST_CLAUDE_BREAK_ON_UPDATE="${DEVBOX_TEST_CLAUDE_BREAK_ON_UPDATE:-0}" \
    DEVBOX_TEST_CLAUDE_UPDATED_VERSION="${DEVBOX_TEST_CLAUDE_UPDATED_VERSION:-}" \
    DEVBOX_TEST_CLAUDE_STUB_STATE="$workdir/claude-stub-version" \
    DEV_USER="$(id -un)" \
    DEV_HOME="$workdir/home" \
    CLAUDE_BIN="$workdir/home/.local/bin/claude" \
    CLAUDE_INSTALLER_URL=https://claude.ai/install.sh \
    CLAUDE_INSTALL_TARGET=latest \
    CLAUDE_REQUIRED_FILE="$workdir/var/lib/devbox-runtime/claude-code-required" \
    "${claude_legacy_env[@]}" \
    PATH="$workdir/fake-bin:$PATH" \
    bash -c 'set -euo pipefail; source "$1"; ensure_claude_code' _ "$function_file"
}

# Calls remove_legacy_claude_installs directly, bypassing ensure_claude_code
# entirely. This is the only way to drive the cleanup with the success marker
# absent -- both of ensure_claude_code's call sites run right after
# claude_record_success has just written it.
run_claude_cleanup() {
  local workdir="$1"
  local function_file="$workdir/ensure-claude.sh"
  local -a claude_legacy_env
  claude_legacy_env_vars "$workdir"

  mkdir -p "$workdir/home"
  extract_claude_step "$function_file"
  env \
    "${claude_legacy_env[@]}" \
    PATH="$workdir/fake-bin:$PATH" \
    bash -c 'set -euo pipefail; source "$1"; remove_legacy_claude_installs' _ "$function_file"
}

test_claude_installs_when_absent() {
  local workdir marker
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  marker="$workdir/var/lib/devbox-runtime/claude-code-installed"

  run_claude_step "$workdir" >/dev/null || fail "install failed"

  grep -qF 'claude-install target=latest' "$workdir/install.log" \
    || fail "installer was not run with target latest"
  grep -qF "home=$workdir/home" "$workdir/install.log" \
    || fail "installer did not run with the dev HOME"
  [ -f "$marker" ] || fail "success marker was not written"
  grep -qF '2.9.9 (Claude Code)' "$marker" \
    || fail "marker does not record the resolved version"
  # A fresh install is already latest; updating it again would just burn a
  # vendor round-trip on every rebuilt box.
  [ ! -e "$workdir/claude-update.log" ] \
    || fail "a fresh install re-ran the vendor updater"
}

test_claude_second_run_is_a_noop() {
  local workdir marker
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  marker="$workdir/var/lib/devbox-runtime/claude-code-installed"

  run_claude_step "$workdir" >/dev/null || fail "first install failed"
  : > "$workdir/install.log"
  : > "$workdir/download.log"
  touch -d '2020-01-01T00:00:00Z' "$marker"
  run_claude_step "$workdir" >/dev/null || fail "second run failed"

  [ ! -s "$workdir/install.log" ] || fail "second run re-ran the installer"
  [ ! -s "$workdir/download.log" ] || fail "second run re-downloaded the installer"
  [ "$(date -u -d "@$(stat -c %Y "$marker")" +%Y)" = 2020 ] \
    || fail "second run rewrote an already-current marker"
}

# Claude Code only self-updates when a dev launches it, so an idle box would
# sit on its install-time version. Both the reported line and the marker must
# describe the version that is on the box AFTER the update.
test_claude_update_runs_as_dev_and_records_the_new_version() {
  local workdir marker out
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  marker="$workdir/var/lib/devbox-runtime/claude-code-installed"
  make_updating_stub_claude "$workdir/home/.local/bin/claude"
  seed_legacy_claude_installs "$workdir"

  out="$(DEVBOX_TEST_CLAUDE_UPDATED_VERSION='2.9.10 (Claude Code)' \
    run_claude_step "$workdir")" || fail "already-installed converge failed"

  [ -f "$workdir/claude-update.log" ] \
    || fail "already-installed converge did not run claude update"
  grep -qF "update user=$test_user" "$workdir/claude-update.log" \
    || fail "claude update did not run as the dev user"
  grep -qF "home=$workdir/home" "$workdir/claude-update.log" \
    || fail "claude update did not run with the dev HOME"
  grep -qF "cwd=$workdir/home" "$workdir/claude-update.log" \
    || fail "claude update did not start from the dev home"
  grep -qF 'claude-code: already installed 2.9.10 (Claude Code)' <<<"$out" \
    || fail "converge did not report the post-update version: $out"
  grep -qF '2.9.10 (Claude Code)' "$marker" \
    || fail "marker does not record the post-update version"
  [ ! -e "$workdir/install.log" ] || fail "an already-installed box re-ran the installer"
  # The legacy cleanup is guarded on the marker, which this path now writes
  # only AFTER the update -- so it has to stay ordered behind it.
  [ ! -e "$workdir/usr/bin/claude" ] \
    || fail "the already-installed path left the retired system install behind"
  [ ! -d "$workdir/npm/@anthropic-ai/claude-code" ] \
    || fail "the already-installed path left the retired npm install behind"

  # An update that changes nothing must not reset installed=, or the fleet's
  # drift trail is destroyed every eight hours.
  touch -d '2020-01-01T00:00:00Z' "$marker"
  DEVBOX_TEST_CLAUDE_UPDATED_VERSION='2.9.10 (Claude Code)' \
    run_claude_step "$workdir" >/dev/null || fail "second converge failed"
  [ "$(date -u -d "@$(stat -c %Y "$marker")" +%Y)" = 2020 ] \
    || fail "marker was rewritten even though the version did not change"
}

# A vendor outage must not fail the converge (which would page the fleet):
# the box still has a working, contract-passing Claude Code.
test_claude_update_failure_is_not_fatal() {
  local workdir marker err
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  marker="$workdir/var/lib/devbox-runtime/claude-code-installed"
  make_updating_stub_claude "$workdir/home/.local/bin/claude"

  if ! err="$(DEVBOX_TEST_CLAUDE_UPDATE_FAIL=1 run_claude_step "$workdir" 2>&1 >/dev/null)"; then
    fail "a failed claude update aborted the converge"
  fi
  grep -qF 'WARN: claude-code: update failed' <<<"$err" \
    || fail "a failed claude update did not warn: $err"
  [ -f "$marker" ] || fail "a failed claude update dropped the success marker"
  grep -qF '2.9.9 (Claude Code)' "$marker" \
    || fail "marker no longer records the version still on the box"
}

# An update that leaves a binary the contract rejects is the one case that
# must fail loudly: the marker is what cleanup, ensure_agent_plugins and
# devbox-bedrock-config read, so it may not outlive the condition it attests.
test_claude_broken_update_fails_and_removes_the_marker() {
  local workdir marker err
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  marker="$workdir/var/lib/devbox-runtime/claude-code-installed"
  make_updating_stub_claude "$workdir/home/.local/bin/claude"

  if err="$(DEVBOX_TEST_CLAUDE_BREAK_ON_UPDATE=1 run_claude_step "$workdir" 2>&1 >/dev/null)"; then
    fail "a contract-breaking update was reported as success"
  fi
  grep -qF 'claude-code:' <<<"$err" \
    || fail "a contract-breaking update did not explain itself: $err"
  [ ! -e "$marker" ] \
    || fail "the success marker outlived a binary that fails the contract"
}

# Regression test: claude_record_success compares the marker's first line
# against ${version%% *}. `cut -d' ' -f1` alone emits one field PER LINE, so
# a multi-line --version string (Claude Code prints one line today, but this
# is defensive) makes the comparison never match, rewriting the marker on
# every 8-hourly converge and destroying the fleet's only drift trail.
test_claude_record_success_is_stable_across_a_multiline_version() {
  local workdir marker
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  marker="$workdir/var/lib/devbox-runtime/claude-code-installed"

  mkdir -p "$workdir/home/.local/bin"
  printf '#!/bin/sh\nprintf "2.9.9 (Claude Code)\\nNode.js v20.11.0\\n"\n' \
    > "$workdir/home/.local/bin/claude"
  chmod 0755 "$workdir/home/.local/bin/claude"

  run_claude_step "$workdir" >/dev/null || fail "first run failed"
  [ -f "$marker" ] || fail "precondition: marker should exist"
  touch -d '2020-01-01T00:00:00Z' "$marker"

  run_claude_step "$workdir" >/dev/null || fail "second run failed"
  [ "$(date -u -d "@$(stat -c %Y "$marker")" +%Y)" = 2020 ] \
    || fail "marker was rewritten even though the multi-line version did not change"
}

# The regression case for the marker-lifecycle fix: a stale marker must never
# outlive the condition it attests.
test_claude_stale_marker_is_removed_before_failed_repair() {
  local workdir marker
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  marker="$workdir/var/lib/devbox-runtime/claude-code-installed"

  run_claude_step "$workdir" >/dev/null || fail "first install failed"
  [ -f "$marker" ] || fail "precondition: marker should exist"

  # Break the binary, then make the repair install fail.
  make_stub_claude "$workdir/home/.local/bin/claude" fail
  if DEVBOX_TEST_CLAUDE_INSTALL_FAIL=1 run_claude_step "$workdir" >/dev/null 2>&1; then
    fail "ensure_claude_code succeeded despite a failing repair"
  fi
  [ ! -f "$marker" ] \
    || fail "stale marker survived a failed repair over a broken binary"
}

test_claude_successful_repair_recreates_the_marker() {
  local workdir marker
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  marker="$workdir/var/lib/devbox-runtime/claude-code-installed"

  run_claude_step "$workdir" >/dev/null || fail "first install failed"
  make_stub_claude "$workdir/home/.local/bin/claude" empty

  run_claude_step "$workdir" >/dev/null || fail "repair failed"
  [ -f "$marker" ] || fail "successful repair did not recreate the marker"
}

test_claude_download_failure_leaves_no_marker() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"

  if DEVBOX_TEST_CLAUDE_DOWNLOAD_FAIL=1 run_claude_step "$workdir" >/dev/null 2>&1; then
    fail "ensure_claude_code succeeded despite a failed installer download"
  fi
  [ ! -f "$workdir/var/lib/devbox-runtime/claude-code-installed" ] \
    || fail "marker written despite a failed download"
}

# Regression test for narrowing the no-claude window: $CLAUDE_BIN must not be
# removed until AFTER we know a replacement can be fetched. Seed a binary
# that fails the contract (as a dangling post-GC symlink would), force the
# installer download to fail, and assert the pre-existing file is still
# there -- a box must never end up with no `claude` at all just because the
# disk or network hiccuped.
test_claude_download_failure_preserves_existing_binary() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  make_stub_claude "$workdir/home/.local/bin/claude" fail

  if DEVBOX_TEST_CLAUDE_DOWNLOAD_FAIL=1 run_claude_step "$workdir" >/dev/null 2>&1; then
    fail "ensure_claude_code succeeded despite a failed installer download"
  fi
  [ ! -f "$workdir/var/lib/devbox-runtime/claude-code-installed" ] \
    || fail "marker written despite a failed download"
  [ -e "$workdir/home/.local/bin/claude" ] \
    || fail "pre-existing claude binary was removed before a replacement was known to be fetchable"
}

seed_legacy_claude_installs() {
  local workdir="$1"
  mkdir -p "$workdir/usr/bin" \
    "$workdir/npm/@anthropic-ai/claude-code" \
    "$workdir/home/.nvm/versions/node/v22.22.2/lib/node_modules/@anthropic-ai/claude-code"
  : > "$workdir/npm/@anthropic-ai/claude-code/package.json"
  : > "$workdir/home/.nvm/versions/node/v22.22.2/lib/node_modules/@anthropic-ai/claude-code/package.json"
  ln -sf ../npm/@anthropic-ai/claude-code/bin/claude.exe "$workdir/usr/bin/claude"
}

test_claude_cleanup_removes_both_legacy_installs() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  seed_legacy_claude_installs "$workdir"

  run_claude_step "$workdir" >/dev/null || fail "install failed"

  [ ! -e "$workdir/npm/@anthropic-ai/claude-code" ] \
    || fail "root-owned npm-global install survived"
  [ ! -L "$workdir/usr/bin/claude" ] || fail "/usr/bin/claude symlink survived"
  [ ! -e "$workdir/home/.nvm/versions/node/v22.22.2/lib/node_modules/@anthropic-ai/claude-code" ] \
    || fail "nvm-global install survived"
}

test_claude_cleanup_keeps_fallbacks_when_contract_fails() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  seed_legacy_claude_installs "$workdir"

  if DEVBOX_TEST_CLAUDE_INSTALL_FAIL=1 run_claude_step "$workdir" >/dev/null 2>&1; then
    fail "ensure_claude_code succeeded despite a failing installer"
  fi

  [ -d "$workdir/npm/@anthropic-ai/claude-code" ] \
    || fail "npm-global install was deleted despite a failed install"
  [ -d "$workdir/home/.nvm/versions/node/v22.22.2/lib/node_modules/@anthropic-ai/claude-code" ] \
    || fail "nvm-global install was deleted despite a failed install"
}

# The guard is unreachable through ensure_claude_code: both of its call sites
# run after claude_record_success has already written the marker. Calling the
# cleanup directly is the only way to cover the fail-safe that keeps a box with
# a broken native claude on its nvm fallback.
test_claude_cleanup_without_the_marker_is_a_noop() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  seed_legacy_claude_installs "$workdir"
  # deliberately no marker

  run_claude_cleanup "$workdir" >/dev/null \
    || fail "cleanup returned non-zero with no marker; run_tool would report a failed concern"

  [ -d "$workdir/npm/@anthropic-ai/claude-code" ] || fail "npm-global install was deleted with no marker"
  [ -L "$workdir/usr/bin/claude" ] || fail "/usr/bin/claude symlink was deleted with no marker"
  [ -d "$workdir/home/.nvm/versions/node/v22.22.2/lib/node_modules/@anthropic-ai/claude-code" ] \
    || fail "nvm-global install was deleted with no marker"
}

# ----- antigravity-cli: install where missing, update everywhere -----

# Fake https://antigravity.google/cli/install.sh: like the vendor's, it puts
# the binary at $HOME/.local/bin/agy.
make_fake_agy_installer() {
  cat > "$1" <<'EOF'
#!/bin/bash
set -euo pipefail
echo "agy install home=$HOME" >> "$DEVBOX_TEST_AGY_LOG"
mkdir -p "$HOME/.local/bin"
printf '#!/bin/sh\n' > "$HOME/.local/bin/agy"
chmod 0755 "$HOME/.local/bin/agy"
printf '1.5.28\n' > "$DEVBOX_TEST_AGY_VERSION_STATE"
EOF
}

run_agy_step() {
  local workdir="$1"
  local function_file="$workdir/ensure-agy.sh"

  sed -n '/^ensure_antigravity_cli()/,/^}/p' "$repo_root/scripts/devbox-toolchain" > "$function_file"
  grep -q '^ensure_antigravity_cli()' "$function_file" || fail "could not extract ensure_antigravity_cli"
  mkdir -p "$workdir/home"
  make_fake_agy_installer "$workdir/agy-install.sh"
  env \
    DEVBOX_TEST_AGY_LOG="$workdir/agy.log" \
    DEVBOX_TEST_AGY_VERSION_STATE="$workdir/agy-version" \
    DEVBOX_TEST_AGY_UPDATE_FAIL="${DEVBOX_TEST_AGY_UPDATE_FAIL:-0}" \
    DEVBOX_TEST_CODEX_INSTALLER_SOURCE="$workdir/agy-install.sh" \
    DEVBOX_TEST_CODEX_DOWNLOAD_LOG="$workdir/download.log" \
    DEVBOX_TEST_CODEX_DOWNLOAD_FAIL="${DEVBOX_TEST_AGY_DOWNLOAD_FAIL:-0}" \
    DEV_USER="$(id -un)" \
    DEV_HOME="$workdir/home" \
    AGY_BIN="$workdir/home/.local/bin/agy" \
    AGY_INSTALLER_URL=https://antigravity.google/cli/install.sh \
    PATH="$workdir/fake-bin:$PATH" \
    bash -c 'set -euo pipefail; source "$1"; ensure_antigravity_cli' _ "$function_file"
}

seed_installed_agy() {
  local workdir="$1"
  mkdir -p "$workdir/home/.local/bin"
  printf '#!/bin/sh\n# dev-installed\n' > "$workdir/home/.local/bin/agy"
  chmod 0700 "$workdir/home/.local/bin/agy"
  printf '1.5.27\n' > "$workdir/agy-version"
}

test_agy_installs_when_absent() {
  local workdir output
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"

  output="$(run_agy_step "$workdir")" || fail "agy install failed"

  [ -x "$workdir/home/.local/bin/agy" ] || fail "agy was not installed"
  grep -qx "agy install home=$workdir/home" "$workdir/agy.log" \
    || fail "the installer must run as dev with the dev home"
  ! grep -q 'agy update' "$workdir/agy.log" || fail "a fresh install must not also update"
  grep -qx 'antigravity-cli: installed 1.5.28' <<< "$output" || fail "unexpected output: $output"
}

test_agy_existing_install_is_updated_not_reinstalled() {
  local workdir output
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  seed_installed_agy "$workdir"

  output="$(run_agy_step "$workdir")" || fail "agy update path failed"

  grep -qx 'agy update' "$workdir/agy.log" || fail "an existing agy must be updated"
  ! grep -q 'agy install' "$workdir/agy.log" || fail "an existing agy must never be reinstalled"
  [ ! -e "$workdir/download.log" ] || fail "an existing agy must not download the installer"
  grep -q 'dev-installed' "$workdir/home/.local/bin/agy" || fail "the dev's agy was overwritten"
  grep -qx 'antigravity-cli: already installed 1.5.28' <<< "$output" || fail "unexpected output: $output"
}

test_agy_update_failure_is_not_fatal() {
  local workdir output
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  seed_installed_agy "$workdir"

  output="$(DEVBOX_TEST_AGY_UPDATE_FAIL=1 run_agy_step "$workdir" 2>&1)" \
    || fail "a failed agy update must not fail the converge"

  grep -q 'WARN: antigravity-cli: update failed with exit 47' <<< "$output" \
    || fail "a failed update must warn: $output"
  grep -qx 'antigravity-cli: already installed 1.5.27' <<< "$output" || fail "unexpected output: $output"
}

test_agy_download_failure_fails() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"

  if DEVBOX_TEST_AGY_DOWNLOAD_FAIL=1 run_agy_step "$workdir" >/dev/null 2>&1; then
    fail "a failed installer download must fail the step"
  fi
  [ ! -e "$workdir/home/.local/bin/agy" ] || fail "nothing may be installed after a failed download"
}

test_agy_is_dispatched() {
  grep -qx 'run_tool antigravity-cli ensure_antigravity_cli' "$repo_root/scripts/devbox-toolchain" \
    || fail "ensure_antigravity_cli is not dispatched by the toolchain"
}

# ----- retired-agents: Vercel AI Gateway wrappers and OpenCode -----

# What the dropped devbox-vercel-gateway and devbox-opencode concerns left on a
# box, plus neighbours that must survive the cleanup.
seed_retired_agent_setups() {
  local workdir="$1" home="$1/home" f
  mkdir -p "$workdir/usr/local/bin" "$workdir/etc/opencode/devbox-vertex" \
    "$workdir/var/lib/devbox-runtime" "$home/.local/bin" "$home/.paseo" \
    "$home/.opencode/bin" "$home/.config/vercel-ai-gateway/inject" \
    "$home/.config/devbox-opencode" "$home/.config/opencode"
  for f in vclaude vcodex devbox-vercel-gateway devbox-opencode \
      devbox-opencode-vertex.mjs devbox-toolchain; do
    printf '#!/bin/sh\n' > "$workdir/usr/local/bin/$f"
    chmod 0755 "$workdir/usr/local/bin/$f"
  done
  printf '{}\n' > "$workdir/etc/opencode/opencode.json"
  printf 'export default {}\n' > "$workdir/etc/opencode/devbox-vertex/index.js"
  printf '2.1.0 installed=2026-11-17T09:56:00+00:00\n' \
    > "$workdir/var/lib/devbox-runtime/opencode-installed"
  : > "$workdir/var/lib/devbox-runtime/opencode-reload-pending"
  : > "$workdir/var/lib/devbox-runtime/paseo-installed"
  printf '#!/bin/sh\n' > "$home/.opencode/bin/opencode"
  chmod 0755 "$home/.opencode/bin/opencode"
  printf '{}\n' > "$home/.opencode/package.json"
  ln -s "$home/.opencode/bin/opencode" "$home/.local/bin/opencode"
  printf '#!/bin/sh\n' > "$home/.local/bin/paseo"
  chmod 0755 "$home/.local/bin/paseo"
  printf 'vck_test\n' > "$home/.config/vercel-ai-gateway/api-key"
  printf '{}\n' > "$home/.config/opencode/opencode.jsonc"
  printf '%s\n' '{"version":1,"daemon":{"listen":"100.64.0.1:6767"},"agents":{"providers":{"opencode":{"enabled":true},"vclaude":{"extends":"claude","command":["/usr/local/bin/vclaude"]},"vcodex":{"extends":"codex","enabled":false}}}}' \
    > "$home/.paseo/config.json"
  chmod 0600 "$home/.paseo/config.json"
}

run_retired_agents_step() {
  local workdir="$1"
  local function_file="$workdir/retired-agents.sh"

  sed -n '/^remove_retired_agent_setups()/,/^}/p' "$repo_root/scripts/devbox-toolchain" \
    > "$function_file"
  grep -q '^remove_retired_agent_setups()' "$function_file" \
    || fail "could not extract remove_retired_agent_setups"
  env \
    DEVBOX_TEST_LOG="$workdir/install.log" \
    DEVBOX_TEST_PASEO_RELOAD_LOG="$workdir/paseo-reload.log" \
    DEVBOX_TEST_PASEO_RELOAD_FAIL="${DEVBOX_TEST_PASEO_RELOAD_FAIL:-0}" \
    DEVBOX_TEST_CODEX_PRUNE_LOG="$workdir/dev-rm.log" \
    DEV_USER="$(id -un)" \
    DEV_HOME="$workdir/home" \
    PASEO_BIN="$workdir/home/.local/bin/paseo" \
    PASEO_CONFIG_DIR="$workdir/home/.paseo" \
    PASEO_CONFIG_FILE="$workdir/home/.paseo/config.json" \
    RETIRED_BIN_DIR="$workdir/usr/local/bin" \
    RETIRED_ETC_DIR="$workdir/etc/opencode" \
    RETIRED_STATE_DIR="$workdir/var/lib/devbox-runtime" \
    PATH="$workdir/fake-bin:$PATH" \
    bash -c 'set -euo pipefail; source "$1"; remove_retired_agent_setups' _ "$function_file"
}

test_retired_agents_removes_gateway_and_opencode() {
  local workdir output p
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  seed_retired_agent_setups "$workdir"

  output="$(run_retired_agents_step "$workdir")" || fail "retired-agents step failed"

  for p in usr/local/bin/vclaude usr/local/bin/vcodex \
      usr/local/bin/devbox-vercel-gateway usr/local/bin/devbox-opencode \
      usr/local/bin/devbox-opencode-vertex.mjs etc/opencode \
      var/lib/devbox-runtime/opencode-installed \
      var/lib/devbox-runtime/opencode-reload-pending \
      home/.opencode/bin home/.local/bin/opencode \
      home/.config/vercel-ai-gateway home/.config/devbox-opencode; do
    [ ! -e "$workdir/$p" ] && [ ! -L "$workdir/$p" ] || fail "retired path survived: $p"
  done
  [ -x "$workdir/usr/local/bin/devbox-toolchain" ] || fail "a live runtime script was removed"
  [ -f "$workdir/var/lib/devbox-runtime/paseo-installed" ] || fail "an unrelated marker was removed"
  [ -f "$workdir/home/.config/opencode/opencode.jsonc" ] \
    || fail "the dev's own OpenCode config was removed"
  [ -f "$workdir/home/.opencode/package.json" ] \
    || fail "only the installer's ~/.opencode/bin may be removed"
  jq -e '.agents.providers == {"opencode":{"enabled":true}}
    and .daemon.listen == "100.64.0.1:6767"' "$workdir/home/.paseo/config.json" >/dev/null \
    || fail "Paseo config kept a gateway provider or lost unrelated settings"
  [ "$(stat -c %a "$workdir/home/.paseo/config.json")" = 600 ] || fail "Paseo config must stay 0600"
  [ "$(wc -l < "$workdir/paseo-reload.log")" -eq 1 ] || fail "Paseo must reload exactly once"
  [ "$(wc -l < "$workdir/dev-rm.log")" -eq 4 ] \
    || fail "every dev-home removal must go through the dev user: $(cat "$workdir/dev-rm.log")"
  [ -n "$output" ] || fail "the removal must be reported"
}

test_retired_agents_second_run_is_a_noop() {
  local workdir output
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  seed_retired_agent_setups "$workdir"
  run_retired_agents_step "$workdir" >/dev/null || fail "first run failed"
  rm -f "$workdir/paseo-reload.log" "$workdir/dev-rm.log"

  output="$(run_retired_agents_step "$workdir")" || fail "second run failed"

  [ -z "$output" ] || fail "a clean box must produce no output: $output"
  [ ! -e "$workdir/paseo-reload.log" ] || fail "a clean box must not reload Paseo"
  [ ! -e "$workdir/dev-rm.log" ] || fail "a clean box must not remove anything"
}

test_retired_agents_retries_a_failed_paseo_reload() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  seed_retired_agent_setups "$workdir"

  if DEVBOX_TEST_PASEO_RELOAD_FAIL=1 run_retired_agents_step "$workdir" >/dev/null 2>&1; then
    fail "a failed Paseo reload must fail the step"
  fi
  [ -x "$workdir/usr/local/bin/vclaude" ] || fail "wrappers must survive a failed reload so the next run retries"
  [ ! -e "$workdir/usr/local/bin/devbox-opencode" ] \
    || fail "a failed reload must not keep the old opencode concern dispatchable"

  run_retired_agents_step "$workdir" >/dev/null || fail "retry failed"
  [ ! -e "$workdir/usr/local/bin/vclaude" ] || fail "retry must remove the wrappers"
  [ "$(wc -l < "$workdir/paseo-reload.log")" -eq 2 ] || fail "retry must reload Paseo again"
}

test_retired_agents_keeps_a_foreign_opencode_link() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"
  seed_retired_agent_setups "$workdir"
  ln -sfn /opt/elsewhere/opencode "$workdir/home/.local/bin/opencode"

  run_retired_agents_step "$workdir" >/dev/null || fail "retired-agents step failed"

  [ -L "$workdir/home/.local/bin/opencode" ] || fail "a link the fleet did not create was removed"
}

test_retired_agents_is_dispatched() {
  grep -qx 'run_tool retired-agents remove_retired_agent_setups' "$repo_root/scripts/devbox-toolchain" \
    || fail "remove_retired_agent_setups is not dispatched by the toolchain"
}

test_codex_connectors_file() {
  local work; work="$(mktemp -d)"; trap 'rm -rf "$work"' RETURN
  # Extract ensure_codex_connectors_file for standalone execution.
  awk '/^ensure_codex_connectors_file\(\)/,/^}$/' "$repo_root/scripts/devbox-toolchain" > "$work/fn.sh"
  [ -s "$work/fn.sh" ] || fail "ensure_codex_connectors_file not found in devbox-toolchain"

  # Non-empty JSON: file written 0644 with exact payload.
  ( set -e
    source "$work/fn.sh"
    DEVBOX_CONNECTORS_FILE="$work/connectors.json" \
    DEVBOX_CODEX_MCP_CONNECTORS='{"tracker":{"url":"https://mcp.tracker.example/mcp","http_headers":{}}}' \
      ensure_codex_connectors_file
  ) || fail "connectors write failed"
  [ "$(cat "$work/connectors.json")" = '{"tracker":{"url":"https://mcp.tracker.example/mcp","http_headers":{}}}' ] \
    || fail "connectors payload mismatch"
  [ "$(stat -c %a "$work/connectors.json")" = 644 ] || fail "connectors file must be world-readable 0644"

  # Empty / absent env: file removed.
  ( source "$work/fn.sh"
    DEVBOX_CONNECTORS_FILE="$work/connectors.json" DEVBOX_CODEX_MCP_CONNECTORS='{}' \
      ensure_codex_connectors_file ) || fail "empty-map run failed"
  [ ! -e "$work/connectors.json" ] || fail "empty map must remove the file"

  # Invalid JSON: fails, leaves no file.
  ( source "$work/fn.sh"
    DEVBOX_CONNECTORS_FILE="$work/connectors.json" DEVBOX_CODEX_MCP_CONNECTORS='not-json' \
      ensure_codex_connectors_file ) && fail "invalid JSON must fail" || true
  [ ! -e "$work/connectors.json" ] || fail "invalid JSON must not write a file"

  echo "PASS codex connectors file"
}

# The 8-hourly converge must stay bounded: a vendor CLI that hangs would wedge
# every later step behind it, and -k is what makes the bound real against an
# updater that ignores SIGTERM. Asserted statically because the kill path only
# shows itself on a process that refuses to die. (The dev-user boundary of the
# updates and of the release pruning is asserted behaviourally, by the fake
# sudo.)
test_cli_updates_are_bounded() {
  local script="$repo_root/scripts/devbox-toolchain"

  grep -qF 'timeout -k 30 300 "$CLAUDE_BIN" update' "$script" \
    || fail "the Claude update is not bounded by timeout -k 30 300"
  grep -qF 'timeout -k 30 300 "$CODEX_BIN" update' "$script" \
    || fail "the Codex update is not bounded by timeout -k 30 300"
}

# The pins only defend the fetches if a manifest that lacks them cannot
# converge at all: require_env must fail closed, before any tool runs.
test_require_env_fails_closed_without_the_pin_env() {
  local out workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  make_fake_bin "$workdir/fake-bin"

  if out="$(env -i PATH="$workdir/fake-bin:/usr/bin:/bin" \
      bash "$repo_root/scripts/devbox-toolchain" 2>&1)"; then
    fail "devbox-toolchain ran without its required pin environment"
  fi
  grep -q 'missing required toolchain environment variables' <<<"$out" \
    || fail "empty environment did not fail closed in require_env"
  local name
  for name in \
      DEVBOX_PASEO_CLI_VERSION \
      DEVBOX_PASEO_CLI_TARBALL_SHA256; do
    grep -q "$name" <<<"$out" || fail "require_env does not require $name"
  done
}

test_needrestart_defers_paseo_before_package_work() {
  local function_file protect_line tools_line workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  function_file="$workdir/ensure-needrestart.sh"

  awk '/^ensure_needrestart_paseo_protection\(\)/,/^}$/' \
    "$repo_root/scripts/devbox-toolchain" > "$function_file"
  [ -s "$function_file" ] || fail "ensure_needrestart_paseo_protection not found"

  NEEDRESTART_PASEO_CONFIG_FILE="$workdir/etc/needrestart/conf.d/99-devbox-paseo.conf" \
    bash -c 'set -euo pipefail; source "$1"; ensure_needrestart_paseo_protection' \
      _ "$function_file"

  grep -qxF '$nrconf{override_rc}{qr(^paseo\.service$)} = 0;' \
    "$workdir/etc/needrestart/conf.d/99-devbox-paseo.conf" \
    || fail "needrestart config does not defer paseo.service"

  protect_line="$(grep -n '^ensure_needrestart_paseo_protection$' \
    "$repo_root/scripts/devbox-toolchain" | cut -d: -f1)"
  tools_line="$(grep -n '^run_tool base-tools ' \
    "$repo_root/scripts/devbox-toolchain" | cut -d: -f1)"
  [ -n "$protect_line" ] && [ "$protect_line" -lt "$tools_line" ] \
    || fail "Paseo protection is not installed before package convergence"
}

extract_steered_display_step() {
  local out="$1" fn
  {
    printf '%s\n' 'APT_GET=(apt-get -o DPkg::Lock::Timeout=300)' 'apt_updated=false' 'apt_needs_update=false'
    for fn in install_if_changed apt_update_if_needed ensure_apt_package ensure_steered_display; do
      sed -n "/^${fn}()/,/^}/p" "$repo_root/scripts/devbox-toolchain"
    done
  } > "$out"
  grep -q '^ensure_steered_display()' "$out" || fail "could not extract ensure_steered_display"
}

run_steered_display_step() {
  local workdir="$1"
  local function_file="$workdir/ensure-steered-display.sh"

  extract_steered_display_step "$function_file"
  DEVBOX_TEST_LOG="$workdir/commands.log" \
    DEVBOX_TEST_PROC_ROOT="$workdir/proc" \
    DEVBOX_TEST_CHROME_STEERED_PID="${DEVBOX_TEST_CHROME_STEERED_PID:-0}" \
    DEVBOX_TEST_DISPLAY_NEEDS_RELOAD="${DEVBOX_TEST_DISPLAY_NEEDS_RELOAD:-no}" \
    DEVBOX_TEST_DISPLAY_PACKAGES_INSTALLED="${DEVBOX_TEST_DISPLAY_PACKAGES_INSTALLED:-0}" \
    DEVBOX_TEST_DAEMON_RELOAD_FAIL="${DEVBOX_TEST_DAEMON_RELOAD_FAIL:-0}" \
    DEV_USER="$test_user" \
    DEV_HOME="$workdir/home" \
    GCP_RUNTIME_BUCKET_FILE="$workdir/etc/devbox/runtime-bucket" \
    CHROME_BIN=/usr/bin/google-chrome-stable \
    TAILSCALE_BIN="$workdir/fake-bin/tailscale" \
    PROC_ROOT="$workdir/proc" \
    VNC_SERVICE_FILE="$workdir/etc/systemd/system/devbox-vnc.service" \
    OPENBOX_SERVICE_FILE="$workdir/etc/systemd/system/devbox-openbox.service" \
    CHROME_STEERED_DROPIN_FILE="$workdir/etc/systemd/system/chrome-steered.service.d/50-devbox-display.conf" \
    PATH="$workdir/fake-bin:$PATH" \
    bash -c 'set -euo pipefail; source "$1"; ensure_steered_display' _ "$function_file"
}

# A GCP box whose boot template already runs chrome-steered headless as PID 4242.
seed_steered_display_box() {
  local workdir="$1"
  make_fake_bin "$workdir/fake-bin"
  mkdir -p "$workdir/etc/devbox" "$workdir/proc/4242" "$workdir/home"
  printf 'bucket\n' > "$workdir/etc/devbox/runtime-bucket"
  printf '%s\0' /usr/bin/google-chrome-stable --headless=new --remote-debugging-port=9222 \
    > "$workdir/proc/4242/cmdline"
}

line_in_log() {
  { grep -nxF -- "$2" "$1" || true; } | head -1 | cut -d: -f1
}

test_steered_display_first_run_makes_chrome_visible_and_publishes_vnc() {
  local workdir vnc openbox dropin reload_line enable_line restart_line package
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  seed_steered_display_box "$workdir"
  vnc="$workdir/etc/systemd/system/devbox-vnc.service"
  openbox="$workdir/etc/systemd/system/devbox-openbox.service"
  dropin="$workdir/etc/systemd/system/chrome-steered.service.d/50-devbox-display.conf"

  DEVBOX_TEST_CHROME_STEERED_PID=4242 run_steered_display_step "$workdir" > "$workdir/out" \
    || fail "steered display first run failed"

  for package in tigervnc-standalone-server tigervnc-tools openbox; do
    grep -qF "install -y $package" "$workdir/commands.log" || fail "did not install $package"
  done
  # Loopback-only and password-gated: VNC stays closed until the dev runs vncpasswd.
  grep -qF 'ExecStart=/usr/bin/Xvnc :1 -localhost -rfbport 5901 ' "$vnc" || fail "Xvnc is not on :1/5901 loopback-only"
  grep -qF -- "-SecurityTypes VncAuth -PasswordFile $workdir/home/.vnc/passwd " "$vnc" || fail "VNC is not gated by the dev's vncpasswd file"
  grep -qxF "User=$test_user" "$vnc" || fail "Xvnc does not run as the dev user"
  grep -qxF 'ExecStart=/usr/bin/openbox' "$openbox" || fail "openbox unit missing its ExecStart"
  grep -qxF 'Environment=DISPLAY=:1' "$openbox" || fail "openbox is not on display :1"
  # The drop-in resets the template's headless ExecStart and runs Chrome on :1.
  grep -qxF 'ExecStart=' "$dropin" || fail "drop-in does not reset the template ExecStart"
  grep -qxF 'Environment=DISPLAY=:1' "$dropin" || fail "drop-in does not put Chrome on display :1"
  grep -qxF 'Wants=devbox-vnc.service devbox-openbox.service' "$dropin" || fail "drop-in does not pull in the display"
  if grep -qF -- '--headless' "$dropin"; then fail "drop-in still runs Chrome headless"; fi
  grep -qF -- '--password-store=basic' "$dropin" || fail "drop-in does not pin the basic cookie store"

  reload_line="$(line_in_log "$workdir/commands.log" 'systemctl daemon-reload')"
  enable_line="$(line_in_log "$workdir/commands.log" 'systemctl enable --now devbox-vnc.service devbox-openbox.service')"
  restart_line="$(line_in_log "$workdir/commands.log" 'systemctl restart chrome-steered.service')"
  [ -n "$reload_line" ] && [ -n "$enable_line" ] && [ -n "$restart_line" ] \
    || { cat "$workdir/commands.log" >&2; fail "expected daemon-reload, display enable and Chrome restart"; }
  [ "$reload_line" -lt "$enable_line" ] && [ "$enable_line" -lt "$restart_line" ] \
    || fail "Chrome must restart only after the display units are loaded and running"
  grep -qxF 'tailscale serve --yes --bg --tcp=5901 tcp://127.0.0.1:5901' "$workdir/commands.log" \
    || fail "VNC port was not published to the tailnet"
}

test_steered_display_steady_state_is_noop() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  seed_steered_display_box "$workdir"

  DEVBOX_TEST_CHROME_STEERED_PID=4242 run_steered_display_step "$workdir" > /dev/null \
    || fail "steered display first run failed"
  : > "$workdir/commands.log"
  DEVBOX_TEST_CHROME_STEERED_PID=4242 DEVBOX_TEST_DISPLAY_PACKAGES_INSTALLED=1 \
    run_steered_display_step "$workdir" > /dev/null || fail "steered display second run failed"

  if grep -Eq 'install -y|daemon-reload|enable --now|restart|tailscale serve --yes' "$workdir/commands.log"; then
    cat "$workdir/commands.log" >&2
    fail "a converged box must not reinstall, reload, restart Chrome or re-publish"
  fi
}

# On a fresh box the boot-time converge runs before the template writes
# chrome-steered.service: lay down the display and drop-in, restart nothing.
test_steered_display_before_bootstrap_writes_chrome_steered() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  seed_steered_display_box "$workdir"

  DEVBOX_TEST_CHROME_STEERED_PID=0 run_steered_display_step "$workdir" > /dev/null \
    || fail "steered display failed before chrome-steered exists"

  [ -f "$workdir/etc/systemd/system/chrome-steered.service.d/50-devbox-display.conf" ] \
    || fail "drop-in must be in place before the template writes the base unit"
  grep -qxF 'systemctl enable --now devbox-vnc.service devbox-openbox.service' "$workdir/commands.log" \
    || fail "display units were not started"
  if grep -qF 'restart chrome-steered' "$workdir/commands.log"; then
    fail "must not restart a chrome-steered that is not running"
  fi
}

test_steered_display_retries_a_failed_daemon_reload() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  seed_steered_display_box "$workdir"

  if DEVBOX_TEST_CHROME_STEERED_PID=4242 DEVBOX_TEST_DAEMON_RELOAD_FAIL=1 \
      run_steered_display_step "$workdir" > /dev/null 2>&1; then
    fail "a failed daemon-reload must fail the step"
  fi
  if grep -qF 'restart chrome-steered' "$workdir/commands.log"; then
    fail "Chrome must not restart onto a unit systemd has not reloaded"
  fi

  : > "$workdir/commands.log"
  DEVBOX_TEST_CHROME_STEERED_PID=4242 DEVBOX_TEST_DISPLAY_PACKAGES_INSTALLED=1 DEVBOX_TEST_DISPLAY_NEEDS_RELOAD=yes \
    run_steered_display_step "$workdir" > /dev/null || fail "retry after a failed reload failed"
  grep -qxF 'systemctl daemon-reload' "$workdir/commands.log" \
    || fail "unchanged files with a pending reload must still reload systemd"
  grep -qxF 'systemctl restart chrome-steered.service' "$workdir/commands.log" \
    || fail "the still-headless Chrome was not restarted on the retry"
}

test_steered_display_skips_boxes_outside_the_gcp_fleet() {
  local workdir
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  seed_steered_display_box "$workdir"
  rm -f "$workdir/etc/devbox/runtime-bucket"

  DEVBOX_TEST_CHROME_STEERED_PID=4242 run_steered_display_step "$workdir" > /dev/null \
    || fail "steered display failed outside the GCP fleet"
  [ ! -e "$workdir/etc/systemd" ] || fail "wrote systemd units on a box outside the GCP fleet"
  [ ! -s "$workdir/commands.log" ] || fail "ran commands on a box outside the GCP fleet"
}

# The drop-in replaces the boot template's ExecStart wholesale, so it must
# carry every template flag except --headless; drift here silently changes
# the Chrome launch surface.
test_steered_display_dropin_keeps_the_template_chrome_flags() {
  local workdir template_flags dropin_flags expected
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' RETURN
  seed_steered_display_box "$workdir"
  DEVBOX_TEST_CHROME_STEERED_PID=0 run_steered_display_step "$workdir" > /dev/null \
    || fail "steered display run failed"

  template_flags="$(sed -n "/<<'CHROME_STEERED_EOF'/,/^CHROME_STEERED_EOF\$/p" \
      "$repo_root/gcp/templates/startup-script.sh.tftpl" \
    | sed -n '/^ExecStart=/,/[^\\]$/p' | tr -d '\\' | tr -s ' \n' '\n' | sed '1d' | grep -v '^$')"
  [ -n "$template_flags" ] || fail "could not read the template chrome-steered ExecStart"
  expected="$( { grep -vx -- '--headless=new' <<<"$template_flags"; printf '%s\n' --password-store=basic --start-maximized; } | sort)"
  dropin_flags="$(grep '^ExecStart=.' "$workdir/etc/systemd/system/chrome-steered.service.d/50-devbox-display.conf" \
    | tr ' ' '\n' | sed '1d' | sed "s#$workdir/home#/home/dev#" | sort)"
  [ "$dropin_flags" = "$expected" ] \
    || fail "drop-in Chrome flags drifted from the template: $(diff <(echo "$expected") <(echo "$dropin_flags") | tr '\n' ' ')"
}

test_steered_display_runs_after_chrome_is_installed() {
  local chrome_line display_line
  chrome_line="$(grep -n '^run_tool google-chrome ' "$repo_root/scripts/devbox-toolchain" | cut -d: -f1)"
  display_line="$(grep -n '^run_tool steered-display ensure_steered_display$' "$repo_root/scripts/devbox-toolchain" | cut -d: -f1)"
  [ -n "$display_line" ] || fail "ensure_steered_display is not dispatched by the toolchain"
  [ "$chrome_line" -lt "$display_line" ] || fail "steered display must run after Chrome is installed"
}

test_steered_display_first_run_makes_chrome_visible_and_publishes_vnc
test_steered_display_steady_state_is_noop
test_steered_display_before_bootstrap_writes_chrome_steered
test_steered_display_retries_a_failed_daemon_reload
test_steered_display_skips_boxes_outside_the_gcp_fleet
test_steered_display_dropin_keeps_the_template_chrome_flags
test_steered_display_runs_after_chrome_is_installed
test_require_env_fails_closed_without_the_pin_env
test_cli_updates_are_bounded
test_needrestart_defers_paseo_before_package_work
test_paseo_new_gcp_bootstrap_installs_pinned_tarball_and_writes_tailnet_config
test_paseo_tarball_download_failure_retains_retry_marker
test_paseo_tarball_sha_mismatch_retains_retry_marker
test_paseo_pinned_version_mismatch_retains_retry_marker
test_paseo_success_reconciles_boot_enabled_daemon
test_paseo_daemon_runner_preserves_then_takes_over_detached_daemon
test_paseo_daemon_runner_picks_foreground_command_by_version
test_paseo_daemon_reload_failure_is_retryable
test_paseo_success_marker_leaves_preinstalled_box_alone
test_paseo_existing_gcp_reconciles_daemon_without_reinstall_and_aws_skips
test_paseo_failure_marker_retries_after_bootstrap
test_paseo_tailscale_failure_retains_retry_marker
test_paseo_verification_failure_retains_retry_marker
test_paseo_invalid_existing_config_retains_retry_marker
test_paseo_merge_preserves_unmanaged_settings_and_success_is_noop
test_paseo_atomic_state_failure_retains_retry_marker
test_codex_new_gcp_bootstrap_and_post_success_noop
test_codex_skips_existing_gcp_and_aws
test_codex_failure_marker_retries_after_bootstrap
test_codex_chmod_failure_keeps_marker_and_cleans_installer
test_codex_success_tombstone_prevents_rearm
test_codex_download_failure_keeps_marker_and_cleans_installer
test_codex_verification_failure_keeps_marker_and_cleans_installer
test_codex_atomic_state_move_failure_retains_retry
test_codex_success_dominates_stale_retry_marker
test_codex_replacement_root_is_eligible_again
test_codex_update_runs_as_dev_and_records_the_new_version
test_codex_update_failure_is_not_fatal
test_codex_update_prunes_superseded_releases
test_codex_prune_skips_an_unrecognised_layout
test_codex_update_is_skipped_when_codex_is_not_installed
test_codex_prune_spares_a_release_a_live_process_runs_from
test_codex_prune_never_deletes_a_symlink_entry
test_codex_prune_refuses_releases_outside_the_dev_home
test_codex_prune_does_not_run_when_the_update_fails
test_codex_connectors_file
test_vscode_new_gcp_bootstrap_and_post_success_noop
test_vscode_skips_existing_gcp_and_aws
test_vscode_failure_marker_retries_after_bootstrap
test_vscode_launcher_install_failure_keeps_marker_and_cleans_tmp
test_vscode_success_marker_repairs_missing_launcher
test_vscode_launcher_stops_when_tailscale_serve_fails
test_agent_plugins_new_gcp_bootstrap_and_post_success_noop
test_agent_plugins_defers_codex_until_login_without_failing
test_agent_plugins_skip_existing_gcp_and_aws
test_agent_plugins_wait_for_codex_and_retry_after_bootstrap
test_agent_plugins_wait_for_claude
test_agent_plugins_ignores_a_present_but_unverified_claude
test_tmux_plugins_clones_pins_and_appends_block
test_tmux_plugins_steady_state_is_noop
test_tmux_plugins_rewrites_drifted_block_and_reloads_running_server
test_tmux_plugins_skips_block_when_conf_missing
test_tmux_plugins_fetch_failure_fails_and_leaves_conf_alone
test_matching_versions_are_noop
test_apt_pin_keeps_newer_installed_version
test_apt_pin_upgrades_older_installed_version
test_nvm_node_gets_corepack_once
test_nvm_node_keeps_dev_installed_pnpm
test_nvm_node_corepack_failure_keeps_old_default
test_containerd_migration
test_claude_contract_accepts_a_good_binary
test_claude_contract_accepts_the_fable_5_1_minimum_version
test_claude_contract_rejects_a_pre_fable_5_1_version
test_claude_contract_rejects_a_directory
test_claude_contract_rejects_non_executable
test_claude_contract_rejects_wrong_owner
test_claude_contract_rejects_nonzero_version
test_claude_contract_rejects_empty_version
test_claude_contract_rejects_missing_binary
test_claude_installs_when_absent
test_claude_second_run_is_a_noop
test_claude_update_runs_as_dev_and_records_the_new_version
test_claude_update_failure_is_not_fatal
test_claude_broken_update_fails_and_removes_the_marker
test_claude_record_success_is_stable_across_a_multiline_version
test_claude_stale_marker_is_removed_before_failed_repair
test_claude_successful_repair_recreates_the_marker
test_claude_download_failure_leaves_no_marker
test_claude_download_failure_preserves_existing_binary
test_claude_cleanup_removes_both_legacy_installs
test_claude_cleanup_keeps_fallbacks_when_contract_fails
test_claude_cleanup_without_the_marker_is_a_noop
test_agy_installs_when_absent
test_agy_existing_install_is_updated_not_reinstalled
test_agy_update_failure_is_not_fatal
test_agy_download_failure_fails
test_agy_is_dispatched
test_retired_agents_removes_gateway_and_opencode
test_retired_agents_second_run_is_a_noop
test_retired_agents_retries_a_failed_paseo_reload
test_retired_agents_keeps_a_foreign_opencode_link
test_retired_agents_is_dispatched

echo "devbox-toolchain tests passed"
