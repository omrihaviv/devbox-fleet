# Devbox quickstart for developers

You have your own devbox, reached over Tailscale — no public application
ports or SSH by default (your admin keeps an IAP breakglass path). Here's
how to use it.

**Contents**

- [First hour](#first-hour)
- [Daily use](#daily-use)
- [Power features](#power-features)
- [What if my box gets rebuilt?](#what-if-my-box-gets-rebuilt)
- [Reporting issues](#reporting-issues)

## First hour

### First time

1. **Install Tailscale** on your laptop (https://tailscale.com/download) and any phones you use.
2. **Sign in** with your `@your-org.com` email — your admin has already invited you.
3. **SSH to your box:** `ssh dev@<your-name>-devbox`
4. On first login, `devbox-onboard` runs automatically — it asks you to:
   - Authenticate GitHub (`gh auth login --web`)
   - Confirm the git config it derives from your GitHub account
   - Authenticate Claude Code
   - Register your org's Codex MCP connectors (if your admin configured any)
   - Clone the team's standard repos into `~/work/`
   - Optionally sign in to [Sentry, Coralogix and PostHog](#cli-integrations) or [ClickUp](#clickup)
   - It also silently wires agent-completion notifications (see "Agent notifications" below)
5. After that, you're done. Future SSH skips onboarding.
6. **Optional — see the shared browser:** run `vncpasswd` once on the box, then connect a VNC client (on a Mac, TigerVNC Viewer — Screen Sharing can't paste) to `<your-box's-tailscale-ip>:5901` to see and drive the Chrome your agents use. Details in [Steerable Chrome](#steerable-chrome-log-in-once-share-with-the-agent).

### Re-running onboarding

If your admin updates the onboarding script (new step, new tool), run `devbox-onboard` manually — idempotent, every step skips if already done.

Want more repos cloned into `~/work/`? Add them to `~/.devbox-repos` (one `owner/repo` per line) and re-run `devbox-onboard` — repos you already have are left alone.

## Daily use

### CLI integrations

Run `devbox-onboard --integrations` to sign in without repeating onboarding.

- `a` selects all five integrations, including write access for Sentry, GitHub and ClickUp.
- `r` selects only Coralogix and PostHog (2–3), both read-only.
- Enter numbers such as `1,3,5` to choose individual integrations.
- Press Enter to skip sign-in. Your box still installs and updates the tools.

1. **Sentry** requests read access and `event:write` to resolve and update
   issues. If you signed in with read-only access, choose `1` and approve the
   upgrade once in your browser. You don't need to sign out first.
2. **Coralogix** creates a read-only US1 profile with the Frequent search
   tier for logs and spans. Existing profiles keep their settings. For OAuth,
   open the link in the [box's browser](#steerable-chrome-log-in-once-share-with-the-agent).
   If using your laptop browser, forward the port in the link's
   `localhost` callback first. For example, if the port is `21783`, run
   `ssh -N -L 21783:127.0.0.1:21783 dev@<your-name>-devbox` in another terminal
   until approval completes.
3. **PostHog** requests read-only access. Choose your region and project.
   `hog` uses `~/work/posthog.json` for the project choice unless a repo has
   its own closer configuration.
4. **GitHub** reuses the login from the first onboarding step or prompts
   if it is missing or expired. The shared `gh` skill updates with the system CLI.
5. **[ClickUp](#clickup)** connects all three harnesses to one login per developer.

Each CLI saves your login on your box. Scheduled updates leave your permissions
unchanged. Coralogix enforces read-only mode locally in the CLI.
Fresh Codex, Claude Code and Antigravity
sessions can discover the same official skills, including sessions started
through Paseo. Existing MCP connections stay available.

### ClickUp

Run `devbox-onboard --integrations` and select **5** or **a**.
Your consent grants **read and write access** and can last for years.
The local bridge exposes reads, task creation and individual task edits.
It blocks other MCP operations such as deletes, bulk changes and posting
comments. A program with direct access to your token can use the broader grant.

Open the sign-in link in the devbox browser and choose your workspace.
For a laptop browser, first forward the callback port in another terminal
with `ssh -N -L 23147:127.0.0.1:23147 dev@<your-name>-devbox`.
Once connected, start fresh Codex, Claude Code or Antigravity sessions.
In Paseo, Antigravity may need a few seconds before ClickUp is available.
If the first prompt misses it, ask again in that conversation.

Agent sessions use the cached token and never open a sign-in tab. If the
token expires or is revoked, select **5** again to sign in, then start a
fresh agent session.

To disconnect, close active agent sessions and run
`devbox-integrations disconnect clickup`. This removes the local bridge
registrations and cached login. Revoke the app's authorization in ClickUp
to invalidate the grant there. Scheduled updates will leave you signed out.

### Claude Code and Bedrock

**`claude`** is preinstalled and self-updates. It runs on your own personal
account, so run `/login` as usual. **`agy`** (Google's Antigravity CLI) is
preinstalled too and also runs on your own account; start it as
`AGY_ADC_AUTH=1 agy` to run on the fleet's Google Cloud project (Vertex AI,
company-billed) instead. It then signs in as the box, unless you have run
`gcloud auth application-default login`, which takes precedence. The box also runs
`claude update`, `agy update` (and `codex update`, where Codex is installed) on
its 8-hourly converge, so even an idle box stays current; old Codex releases
are pruned automatically so they can't fill your disk.

If your admin enabled **Bedrock federation** for the fleet, your box also has
**`bclaude`**: it runs Claude Code on **Amazon Bedrock** through a shared
workload role (the box federates its GCP identity to AWS — no personal AWS
credentials involved). Reach for `bclaude` when you want the shared Bedrock
model; `bdcc` is the same with permission prompts disabled.

If your org also has a Claude.ai plan, its org connectors do not load while
Claude Code is running on Bedrock — they appear in `/mcp` under plain
`claude`, but never in a `bclaude` session.

With federation enabled, Paseo also offers **Claude (Bedrock)** as a managed
agent. It appears only after you restart the managed daemon with
`sudo systemctl restart paseo`—Paseo reads its config once at startup. Paseo's
plain **Claude** entry still uses your personal login, and **Codex** is
already on Bedrock via `~/.codex/config.toml`.

### Mosh and tmux

`mosh dev@<your-name>-devbox` for roaming-tolerant sessions (e.g. iPhone over cellular). Mosh uses UDP; Tailscale tunnels it, so the firewall stays closed to the public internet.

`tmux` is preinstalled for persistent sessions that survive disconnects: start with `tmux new -s work`, detach with `Ctrl-b d`, reattach with `tmux attach -t work`. Pair with mosh for the most resilient setup over flaky networks.

Prefer your session to survive SSH drops automatically? Run `touch ~/.auto-tmux` once — then every login auto-attaches to a persistent `main` session, so a dropped connection reattaches where you left off (handy for long `claude`/`gh` flows). Delete the file to go back to a plain shell.

Your tmux layout also survives **reboots and rebuilds**: every box has [tmux-resurrect](https://github.com/tmux-plugins/tmux-resurrect) and [tmux-continuum](https://github.com/tmux-plugins/tmux-continuum) installed fleet-wide. Continuum autosaves your sessions/windows/panes/cwd every 15 minutes and restores them automatically when the tmux server starts; save manually with `prefix + Ctrl-s`, restore manually with `prefix + Ctrl-r`. Saves live in `~/.tmux/resurrect/` on your persistent disk. The plugins load from a managed block at the **end** of `~/.tmux.conf` — don't edit inside its markers (it's rewritten centrally), and keep any `status-right` customization *above* it, or continuum's autosave silently stops. Other `@resurrect-*`/`@continuum-*` options are yours to set above the block.

### VS Code for the web

Every devbox includes the `devbox-vscode` launcher. Run:

```bash
devbox-vscode
```

It keeps VS Code bound to loopback on the box and publishes it through tailnet-authenticated Tailscale Serve — `tailscale serve status` on the devbox shows your session's `https://<machine>.<tailnet>.ts.net` URL. Do not add a public GCP firewall rule and do not use Funnel for VS Code.

### iOS

Termius or Blink Shell both work with Tailscale's iOS app. Add `<your-name>-devbox` as a host with user `dev`.

## Power features

### Org MCP connectors for Codex

If your admin configured `codex_mcp_connectors` in the fleet's Terraform,
onboarding pre-registers those remote MCP servers for Codex. Authentication
is per developer and deferred until you want to use a server; no credentials
are stored in the devbox image or fleet configuration. Authenticate with:

```bash
codex mcp login <name>
codex mcp list
```

Codex stores and refreshes its OAuth credentials after you authorize access.

### Paseo

Your box comes with the [Paseo](https://github.com/getpaseo/paseo) CLI preinstalled (at a fleet-pinned version — update it from the Paseo app whenever you want a newer one) and preconfigured for direct Tailscale access. Paseo runs continuously as a boot-enabled systemd service:

```bash
paseo daemon status
sudo systemctl status paseo
sudo systemctl restart paseo
```

Add the daemon as a direct connection in Paseo using `http://<machine>.<tailnet>.ts.net:6767` — print the box's exact DNS name with `tailscale status --json | jq -r '.Self.DNSName'` — or use the address from `tailscale ip -4` with port `6767`. The daemon listens only on the box's Tailscale IPv4 address; Paseo's hosted relay is disabled. There is no separate Paseo password for now, so the existing tailnet policy—your Tailscale identity and developers explicitly granted access to your machine can reach its daemon, and devbox admins can reach every machine—is the access boundary.

The service restarts Paseo if it exits and brings it back after every
reboot, so do not use `paseo daemon stop` for a lasting stop—systemd
intentionally starts it again.

### Agent notifications

Onboarding wires Claude Code (`Stop` + `Notification` hooks) and Codex (`notify`) to `~/bin/tmux-osc-notify.sh`, which broadcasts an OSC 777 escape to every terminal attached to your **current tmux session**. Codex subagent completions are filtered out, so only the completed user-facing turn notifies. If your terminal supports OSC 777 desktop notifications (Ghostty, WezTerm, cmux, …), you get one when an agent finishes a turn or asks for input; terminals that don't (e.g. Termius) silently ignore the bytes. Notes:

- Only fires inside tmux, and only to clients attached at that moment — run agents in a tmux session (pairs well with `~/.auto-tmux`).
- Most terminals suppress the banner while their window is focused; check your notification history if you expected one.
- Want a phone push? Uncomment the `ntfy` line at the bottom of `~/bin/tmux-osc-notify.sh` (read its privacy note first). Your edits to that file survive onboarding re-runs.
- Notification bodies include the agent's last message, which lands in your desktop notification history; swap the `jq` body extraction in the hook commands for a static string if you'd rather not.

### Sharing a dev server publicly (Tailscale Funnel)

Need someone who *isn't* on Tailscale — a teammate, a client — to look at something running on your box (e.g. a Next.js dev server on port 3005)? **Tailscale Funnel** gives you a public HTTPS URL with nothing to install on their end. In a spare shell (or tmux pane):

```bash
tailscale funnel 3005     # prints your public URL, then serves until you stop it
# → https://<your-name>-devbox.<tailnet>.ts.net   (send this; opens in any browser)
```

Press **Ctrl-C** to stop — that cleanly removes just this funnel. Check what's live anytime with `tailscale funnel status` (read-only, no sudo). `dev` is a Tailscale operator, so you can start and stop Funnel without `sudo`.

Prefer not to hold a shell open? `tailscale funnel --bg 3005` runs it in the background. But the only way to stop a backgrounded funnel is `tailscale funnel reset`, which clears the box's **entire** serve/funnel config — including the steered-Chrome `:9222` and `:5901` serves. If you hit that, restore them with `tailscale serve --yes --bg --tcp=9222 tcp://127.0.0.1:9222` and `tailscale serve --yes --bg --tcp=5901 tcp://127.0.0.1:5901`.

**The URL is public and unauthenticated** — anyone who has it can reach that port. Only funnel what you mean to share, and stop it when you're done. Funnel serves on public port 443; to expose a second service at the same time, use `--https=8443` or `--https=10000`.

### Chrome on the devbox

You have two Chrome MCP servers registered with Claude Code on the devbox:

| MCP server                  | Chrome process                    | When to ask Claude for it |
|-----------------------------|------------------------------------|---------------------------|
| `chrome-devtools`           | spawned per session, isolated profile, dies when MCP closes | Unauthenticated work — screenshots, scraping public pages, lighthouse runs. Fresh state every time. |
| `chrome-devtools-steered`   | attaches to the long-lived `chrome-steered.service` (CDP on `127.0.0.1:9222`, persistent `--user-data-dir`) | Anything that needs YOUR logged-in session — "post to my Slack", "check our Linear board", "drive this internal dashboard". |

#### Steerable Chrome (log in once, share with the agent)

`chrome-steered.service` runs continuously on the box, as a normal Chrome window on a virtual screen. You see and drive that screen from your laptop over VNC; Claude attaches to the same browser to inherit whatever you've logged into.

**One-time setup — set a VNC password** (VNC logins are refused until you do):

```bash
ssh dev@<your-name>-devbox vncpasswd
```

Pick at least 6 characters (only the first 8 count) and answer `n` to the view-only question. The password lives in `~/.vnc/passwd` on your persistent disk, so it survives rebuilds. Run `vncpasswd` again any time to change it; no restart needed.

**To drive it:**

1. Find your devbox's Tailscale IPv4 — from any tailnet-connected device:
   ```bash
   tailscale ip --4 <your-name>-devbox
   ```
2. Connect a VNC client to `<that-ip>:5901` and enter the VNC password. Use a client that shares the clipboard — on a Mac, [TigerVNC Viewer](https://tigervnc.org) (`brew install --cask tigervnc`). macOS's built-in Screen Sharing (`vnc://<that-ip>:5901`) connects too, but it does not send your Mac's clipboard to the box, so pasting into the browser fails. No SSH tunnel — the devbox publishes 5901 to the tailnet via `tailscale serve`, and your Tailscale identity already reaches your box.
3. You now see the steered Chrome: tabs, address bar, extensions, file pickers. Navigate, log in, complete MFA. Auth state lands in `/home/dev/.local/share/chrome-steered/` on the box and survives instance rebuilds (it's on your persistent disk).

**To hand off to an agent:** ask Claude to "use the steered Chrome" (or name `chrome-devtools-steered` explicitly). The agent opens a tab in the same Chrome window and inherits your cookies/local-storage. Keep the VNC window open to watch it work, and take over at any point (a CAPTCHA, an MFA prompt), then hand back.

**DevTools instead of VNC:** the CDP endpoint is still published on 9222. In your laptop's Chrome, open `chrome://inspect/#devices`, click **Configure...**, add `<that-ip>:9222`, then **inspect** a page for the **Sources / Console / Network** panels. You **must** use the IP, not the MagicDNS hostname — Chrome's CDP rejects hostnames (a DNS-rebinding guard no flag overrides). Tailscale IPs are stable across rebuilds.

**To stop / restart:** `sudo systemctl stop chrome-steered` and `sudo systemctl start chrome-steered` on the box. The service auto-restarts on crash (`Restart=always`) — and when you close its last window, so closing the window is a quick way to restart Chrome (open tabs are lost; logins are kept). The screen itself is `devbox-vnc.service` (with `devbox-openbox.service` as its window manager); Chrome reconnects on its own if it restarts.

**Caveats:**
- Hardware security keys and your laptop's passkeys do NOT reach the box over VNC — use an authenticator app, push, or email-link login.
- Copy and paste work both ways with a clipboard-sharing client such as TigerVNC Viewer (not macOS Screen Sharing). Inside the remote Chrome use **Ctrl**+C / **Ctrl**+V — it runs on Linux, so ⌘ shortcuts don't apply.
- Your laptop's password manager does NOT reach the box either — type, paste, or install your password manager's extension in the steered Chrome.
- Two viewers at once (VNC from two laptops, or VNC plus a `chrome://inspect` screencast) fight over the same mouse and keyboard; use one at a time.
- The steered Chrome is a creds aggregator: anyone with shell access as `dev` on the box can drive it. Tailscale identity + your SSH key are the access boundary. Be deliberate about which orgs you log into.

#### Ephemeral Chrome (`chrome-devtools` MCP)

Used by Claude for fire-and-forget Chrome work. No persistent state, no fixed CDP port — Chrome only exists while the MCP call is running. To **watch** what Claude is doing in real time (rare; usually screenshots from Claude are enough):

1. While a Claude MCP session is active, find the chrome listener on the devbox:
   ```bash
   ssh dev@<your-name>-devbox 'sudo ss -ltnp | grep -E "chrome|node"'
   ```
2. Note the loopback port (e.g. `127.0.0.1:NNNNN`).
3. Tunnel that port from your laptop: `ssh -N -L NNNNN:localhost:NNNNN dev@<your-name>-devbox`.
4. Open `chrome://inspect` on your laptop, configure target `localhost:NNNNN`.

If no chrome/node TCP listener is shown, your MCP version is using a unix-domain socket — there's nothing to tunnel; ask Claude for screenshots instead.

### Docker

Docker Engine + Compose plugin are pre-installed. Both `/var/lib/docker` and `/var/lib/containerd` (where Docker ≥ 29's containerd image store keeps image layers) live on your persistent disk, so images and named volumes survive box rebuilds. You're in the `docker` group; no sudo needed. Don't relocate Docker/containerd data roots in `daemon.json` or `config.toml` — the bind mounts already put them on the data volume, and hand-edits are lost on rebuild.

## What if my box gets rebuilt?

Your `/home` (work, auth tokens, git repos, Claude config, the steered Chrome's logins and your VNC password), Docker images, and Tailscale identity all live on a persistent disk that survives instance rebuilds. After a rebuild, the onboarding marker `~/.devbox-onboarded` is still there, so onboarding does not re-run.

The same applies to resizes: if you need more CPU, RAM, or disk, ask your admin — your box restarts once and everything on your disk stays.

## Reporting issues

Tell your admin. They'll check `/var/log/devbox-startup.log` and
`journalctl -t devbox-converge` on the box (via IAP breakglass if Tailscale
is down).
