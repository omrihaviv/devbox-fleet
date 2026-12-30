# Changelog

Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Fixed

- A pinned apt package whose installed version is newer than its pin (a dev's
  manual `apt upgrade`) no longer fails every converge run on that box with a
  refused downgrade; convergence keeps the newer version and reports it. This
  had left three boxes failing for up to three weeks on the `nodejs` pin.
- New *devbox converge failing (2+ failed runs in 23h)* alert. It counts failed
  converge timer runs per machine and stays open while they continue, unlike
  the staleness alert, which Cloud Monitoring auto-closes after 7 days even if
  the box is still failing.
- Ops Agent convergence now checks the installed package status and version,
  repairs drift even when the version marker is stale, and verifies package
  installation before recording success. Missing or stale markers on a
  correct installation are repaired without reinstalling or restarting it.
  The example configuration now pins Ops Agent 2.70.0.

### Changed

- Devboxes move from Node 22 to Node 26 LTS, for both `/usr/bin/node` and the
  NVM default that Paseo and its agents use. Node 26 no longer bundles
  Corepack, so convergence installs it on the default Node, which keeps
  `corepack`, `pnpm` and `yarn` working; a dev's own pnpm or yarn is left
  alone. A running Paseo daemon switches on its next restart.

### Added

- Nested virtualization on every box, so devs can run KVM guests. Existing
  boxes pick it up through one stop/start each (see the runbook). Machine
  families that don't support it (E2, AMD except N4D, M1-M3) are now rejected
  at plan time.
- All boxes install and update Sentry (`sentry`), Coralogix (`cx`) and PostHog
  (`hog`) on the existing runtime schedule. Codex, Claude Code and Antigravity
  share five official skills, including the one for the installed GitHub CLI.
  In `devbox-onboard --integrations`, `a` selects all five integrations with
  write access for Sentry, GitHub and ClickUp. The read-only shortcut `r`
  selects only Coralogix and PostHog. Existing read-only Sentry users can
  select `1` to approve `event:write` and start resolving issues.
- ClickUp is available through option `5` in `devbox-onboard --integrations`.
  Codex, Claude Code and Antigravity share one login per developer on each
  box. The bridge permits reads and individual task creation and edits.
  Use `devbox-integrations disconnect clickup` to disconnect locally.
- Antigravity CLI (`agy`) on every box. A new `antigravity-cli` toolchain
  step installs it with the vendor's `install.sh` (as `dev`) wherever
  `~/.local/bin/agy` is missing, and runs `agy update` on every converge, so
  idle boxes stay current. A box that already has `agy` is only updated,
  never reinstalled. Update failures warn and retry on the next converge.
  `AGY_ADC_AUTH=1 agy` runs it on Vertex AI as the box's service account,
  billed to the project, through the `devboxVertexPredict` custom role
  (`aiplatform.endpoints.predict` only), which Terraform now manages in
  `gcp/iam.tf`.
- The steered Chrome is now a visible browser window that devs see and drive
  over VNC, rolled out by convergence (canary → promote, no rebuild). A new
  `steered-display` toolchain step installs TigerVNC and openbox, runs the
  virtual display `:1` as `devbox-vnc.service` (loopback-only, published to
  the tailnet on `:5901`) with `devbox-openbox.service` as window manager, and
  adds a drop-in that runs the boot template's `chrome-steered.service`
  headful on that display. VNC logins use the dev's own `vncpasswd` password
  and are refused until one is set. The agent still attaches over CDP on
  `:9222`, so a dev can watch it work and take over. Chrome now runs with
  `--password-store=basic`, the store the headless profiles already use, so
  existing logins survive; the first converge restarts the steered Chrome
  once, closing its open tabs.
- Convergence now runs the vendors' own updaters on every 8h run, on boxes
  where the CLI is already installed: `claude update` and
  `codex update` (`CODEX_NON_INTERACTIVE=1`), each as `dev` under
  `timeout -k 30 300`. Both are non-fatal — a failure logs a `WARN` line to the
  converge journal, leaves the run successful, and the next converge retries.
  The one exception: a Claude update that no longer satisfies the install
  contract invalidates the marker and fails that converge so the normal repair
  path reinstalls. Every Codex release directory except the one `current`
  points at, or one a live `codex` process still runs from, is pruned, so
  `~/.codex/packages/standalone/releases` no longer grows unbounded. The
  version markers are rewritten only when the version changes, so their
  `installed=` timestamp stays the drift trail.
- Opt-in Vercel AI Gateway wrappers: setting `vercel_ai_gateway` publishes
  `vclaude`/`vcodex`, registers **Claude (Vercel Gateway)** and
  **Codex (Vercel Gateway)** in Paseo (live-reloaded), and pre-creates an empty
  0600 `~/.config/vercel-ai-gateway/api-key` for each dev's own key. Plain
  `claude`/`codex` and personal settings are untouched; `null` removes the
  managed wrappers and providers. Dev edits inside the two Paseo entries
  (`enabled`, `models`, `env`, ...) survive re-converges. The admin runbook now
  documents that an unpinned canary is reverted by the next timer run.
- Claude Fable 5.1 (`global.anthropic.claude-fable-5-1[1m]`) as the fleet
  Bedrock default, with Fable 5 retained in bclaude's `/model` picker. The
  runtime now requires Claude Code 2.1.255 or newer and uses the authorized
  Bedrock Runtime inference-profile route instead of Mantle. Paseo versions
  supporting live reload apply this provider configuration without restarting
  the daemon or active agents; older versions retain restart-based updates.
  Package convergence now also defers `paseo.service` in Ubuntu `needrestart`.
- Claude Sonnet 5 (`global.anthropic.claude-sonnet-5[1m]`) in the fleet
  Bedrock defaults: offered in bclaude's `/model` picker and Paseo's
  Claude (Bedrock) provider, and pinned as Claude Code's "sonnet" alias via
  `ANTHROPIC_DEFAULT_SONNET_MODEL`.

### Removed

- The Vercel AI Gateway wrappers (`vclaude`/`vcodex`, their Paseo providers,
  and the `vercel_ai_gateway` variable) and the OpenCode setup with its
  keyless Vertex plugin. A new `retired-agents` toolchain step removes what
  they left on each box, including each dev's
  `~/.config/vercel-ai-gateway` key directory and the fleet-installed
  OpenCode binary; devs' own OpenCode config and sessions stay. Revoke the
  per-dev gateway keys in the Vercel dashboard. The Vertex AI API and the
  devbox service account's `devboxVertexPredict` grant stay, now for `agy`
  (see Added).

### Security

- The Paseo bootstrap install now fetches an exact-version registry tarball
  (`toolchain.paseo_cli_version`) verified against
  `toolchain.paseo_cli_tarball_sha256` instead of `npm install @latest`;
  dev-triggered Paseo updates from the app keep working.
- The Claude Code and Codex installer scripts stay root-owned and
  dev-read-only through execution. Their fetches deliberately trust the
  vendor origins without a sha pin: pins were tried and removed the same day
  because the URLs float, so every legitimate installer update broke the
  repair/bootstrap path until an admin re-pinned.
- Codex Superpowers now installs from Codex's authenticated official
  marketplace (`openai-curated`) instead of the plugin author's personal
  repository. Logged-out bootstrap runs defer this step without failing
  convergence and retry automatically after the developer signs in.

## [0.1.0] — 2026-08-10

Initial public release.

- Terraform root (`gcp/`) — per-dev instances, persistent data disks, daily
  snapshots, Tailscale access with IAP breakglass, monitoring, and
  tailnet ACL management.
- Runtime convergence with canary → promote rollouts.
- First-login developer onboarding (`devbox-onboard`).
- Optional AWS Bedrock federation (`aws-federation/`).
- Public-repo packaging: README, quickstarts, FAQ, agent setup playbook,
  `scripts/preflight` doctor, CI.
