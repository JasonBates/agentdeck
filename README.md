# AgentDeck

A glanceable dashboard for your [Herdr](https://herdr.dev/) coding-agent sessions,
served from a Mac to any browser on your Tailscale network. Put an old iPad next to the
keyboard and it shows every Claude Code, Codex, pi and Antigravity session at once: which one is
working, which one finished while you were looking elsewhere, and what each one is
actually doing, in a title, a subtitle and an outcome written by a local model from the
session's own transcript. Tap a card to focus its pane or open the corresponding app thread.

```
Herdr (Unix socket)  →  agentdeck-bridge (Swift, macOS)  →  SSE  →  browser
                              ↑                                        │
                    herdr focus / create tab  ←───────── POST actions ─┘
```

This is the macOS-native original, built around launchd, Tailscale Serve, Herdr's
sidebar and CodexBar. A portable Rust version for macOS, Linux and Windows lives at
[JasonBates/agentdeck-rs](https://github.com/JasonBates/agentdeck-rs). The idea started
as a retarget of [spencerbull/xeneon-edge-agents](https://github.com/spencerbull/xeneon-edge-agents)
from Omarchy/Quickshell to macOS.

## What it does

- One feed for Claude, Codex, pi and Antigravity CLI (`agy`) sessions, grouped by repository. Linked worktrees
  stay under one project pill and keep their own workspace label on the card.
- Live state pushed over Server-Sent Events. A focus change on the desktop reaches the
  panel in 25 to 90 ms; a one-second poll remains as a reconciliation backstop.
- Each card shows the title, current focus and context gauge. One status takes
  up to two lines. **Ask** takes priority, followed by **Next**, then **Done**.
  On a desktop, hover over the status for the other details.
- **All** opens by default. **Herdr** shows terminal panes, **Claude** shows remote
  Claude threads and **Codex** appears when a Codex Desktop thread is available.
  Each board remembers its own arrangement per device. Long-press and drag
  to arrange cards. Project filters work across boards. **+** opens a new
  Herdr tab in the selected project.
- A pill for a folder that is not a repository, such as a notes vault, if you name it in
  `AGENTDECK_FOLDER_PILLS`: every card, of any agent and on any board, working in or
  below that folder, under the folder's own name. A session started elsewhere joins it
  once it reads or edits a file there, so one started at the top of a vault still lands
  under the folder it is working in.
- An accepted title also becomes the Herdr tab label, so the sidebar and the deck agree.
  A Claude session renamed with `/rename` keeps that name as its title; the model then
  writes only the subtitle and outcome. `/rename auto` hands the title back to the model.
- Machine load, memory, the local model's residency and latency, and optionally your
  Claude and Codex quota windows in the footer.
- Optionally, an [AeroSpace](https://github.com/nikitabobko/AeroSpace) workspace bar
  above the cards: nine workspaces in three bracketed groups of three, one per monitor,
  each listing up to three apps with their icons. Tap one to switch to it on the Mac.

Every feed degrades loudly: a dead source renders as "unavailable", never as a stale
value that still looks live. The design behind all of this, including the traps found
along the way, is in [docs/design.md](docs/design.md).

## What it reads on your machine

Read this before installing. AgentDeck is local-first, but it reads more than most
dashboards do, because that is where the useful signal is.

- **Herdr state** through `herdr api snapshot` and the event socket, plus the visible
  screen of working panes (and idle Claude and Codex panes every 5 s) to parse phase and
  background-work lines.
- **Agent transcripts on disk**: `~/.claude/projects`, `~/.codex/sessions`, the pi
  session path Herdr reports, and for Antigravity the conversation's `transcript.jsonl`
  under `~/.gemini/antigravity-cli/brain` (or `~/.gemini/antigravity/brain`). Bounded excerpts of your own prompts and the agent's
  replies are sent to **Ollama on 127.0.0.1** to generate headings. Nothing is sent
  anywhere else. Set `AGENTDECK_MODEL=off` and no transcript text leaves the process.
- **Codex Desktop**, only with `AGENTDECK_CODEX_DESKTOP=1` and a configured
  `AGENTDECK_REMOTE_WORKSPACE`. The bridge opens `~/.codex/state_5.sqlite` and
  `~/.codex/thread_history_1.sqlite` read-only. All and Codex show up to 12
  top-level user threads while running and for 30 minutes after the last turn.
  In-progress threads without updates for a day expire. Archived threads, child
  agents and sessions already shown in a terminal are excluded. Cards use the
  same local transcript summaries as terminal sessions. Taps send a
  `codex://threads/<id>` link to the selected Mac, which needs that thread available.
- **Antigravity's conversation list**, only with `AGENTDECK_AGY_THREADS=1`:
  `~/.gemini/antigravity-cli/conversation_summaries.db` (each conversation's id, title,
  folder, run state and last change), each one's `annotations/<id>.pbtxt` (whether it is
  archived) and the installation id in `antigravity_state.pbtxt`. Conversations behind
  `agy remote-control serve` that have not been archived (or, with
  `AGENTDECK_AGY_RECENT_HOURS` set, are running or changed within that many hours) become cards
  on All and under the **agy** pill; tapping one opens it at antigravity.google.com in the browser of the
  Mac whose deck was tapped. Taps do nothing unless `AGENTDECK_AGY_WEB_ACCOUNT` gives the
  email of the Google account the Antigravity server is signed in with; the link names
  that account, so it does not depend on the order of accounts in a browser. `AGENTDECK_AGY_BROWSER` names a
  Chromium browser (for example `Google Chrome`) whose existing Antigravity tab is reused
  through AppleScript, so taps do not pile up tabs; macOS asks once for permission to
  control it. It needs `AGENTDECK_REMOTE_WORKSPACE` too.
- **A heading log** at `~/.local/state/agentdeck/headings.jsonl`: every generated
  heading, accepted or rejected, with the pane and transcript path. It rolls at 20 MB.
  Delete it whenever you like.
- **AeroSpace windows and workspaces**, only if AeroSpace is installed, through
  `aerospace list-workspaces`, `aerospace list-windows` and `aerospace subscribe`: app
  names, bundle ids and which workspace each window is on. App icons come from macOS.
  Every subscribe event triggers a re-read. Builds whose `aerospace subscribe` has
  `window-closed` and `window-moved` push window changes, so the backstop re-read is slow;
  stock AeroSpace lacks them, so the bar falls back to polling window changes.
  `AGENTDECK_AEROSPACE_WORKSPACES` (default `1,…,9`), `AGENTDECK_AEROSPACE_INTERVAL`
  (backstop with window events, default 60 s) and `AGENTDECK_AEROSPACE_POLL` (without
  them, default 5 s) tune it.
- **Claude and Codex quota**, only if you install CodexBar and grant Full Disk Access.
  CodexBar reads Safari's cookie jar and calls undocumented provider endpoints. The last
  good reading is cached at `~/.cache/agentdeck/capacity.json`.

There is no telemetry, no account and no cloud model. The bridge binds `127.0.0.1` only.
Tailscale Serve, if you use it, makes the deck reachable by every device in your tailnet
and nothing outside it. There is no login on top of that, so treat the deck as visible to
everyone in the tailnet, actions included, and never expose it with `tailscale funnel`.

## Requirements

| | Why | Check |
|---|---|---|
| macOS 14+ with Xcode 16 | Swift 6 toolchain to build | `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift --version` |
| **Herdr** ≥ 0.8.0 | the whole data model | `herdr status` |
| Ollama with `gemma4:12b` | generated card headings (recommended) | `ollama list` |
| Tailscale | reach the deck from other devices (optional) | `tailscale status` |
| Developer ID identity | keeps the Full Disk Access grant across rebuilds (optional) | `security find-identity -v -p codesigning` |
| CodexBar | quota in the footer (optional) | `brew install --cask codexbar` |

Without Ollama the deck still runs; cards fall back to Herdr's terminal titles. Without
Tailscale it stays on `127.0.0.1`. Without a Developer ID it is signed ad hoc, which only
matters for the quota feature. `gemma4:12b` is 7.6 GB on disk and about 8 GB resident;
smaller alternatives and the reasons for the default are in
[docs/design.md](docs/design.md#model-choice).

## Install

```bash
git clone https://github.com/JasonBates/agentdeck.git
cd agentdeck
./Scripts/setup
```

`setup` checks the prerequisites, reports which optional ones are missing, pulls the
heading model if Ollama is running, then hands over to the installer. For every later
update:

```bash
./Scripts/install.sh
```

The installer builds a release binary, installs it to `~/.local/bin/agentdeck-bridge`,
signs it, writes a LaunchAgent (`com.agentdeck.bridge`) with `KeepAlive` and
`RunAtLoad`, starts it, merges the sidebar fragment in
[`Config/herdr-sidebar.toml`](Config/herdr-sidebar.toml) into `~/.config/herdr/config.toml`
(keeping the first pre-change file as `config.toml.before-agentdeck`), and, when
Tailscale is connected, publishes the deck as described in the next section. No
machine-specific file is checked in; everything is derived from the current account.

```bash
./Scripts/install.sh --uninstall             # stop the agent, remove plist, binary, routes, sidebar table
./Scripts/install.sh --uninstall --dry-run   # print what that would remove
```

Uninstalling preserves every other Herdr setting and keeps `~/Library/Logs/agentdeck.log`
deliberately: it is the only record of why a bridge was misbehaving before it was removed.

Service commands, should you need them:

```bash
launchctl kickstart -k gui/$(id -u)/com.agentdeck.bridge   # restart
launchctl bootout   gui/$(id -u)/com.agentdeck.bridge      # stop
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.agentdeck.bridge.plist
```

For a foreground run instead of the service:

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift run AgentDeckBridge
```

Then open <http://127.0.0.1:9798>.

## Reach it from another device

The bridge never leaves loopback. Tailscale Serve puts TLS in front of it and makes it
reachable from every device in your tailnet, with a certificate Safari accepts for
Add-to-Home-Screen. The installer does this for you when Tailscale is connected:

```
https://<machine>.<tailnet>.ts.net/deck
https://<machine>.<tailnet>.ts.net:9797/
```

Before this can work, your tailnet needs **MagicDNS** and **HTTPS certificates** enabled
(admin console, DNS page); `tailscale serve` names the missing setting if they are not.
`tailscale status` shows the machine's name. Two things then have to agree, and the
installer sets both:

1. **Serve routes.** `tailscale serve --bg --set-path=/deck http://127.0.0.1:9798` and
   `tailscale serve --bg --https=9797 http://127.0.0.1:9798`. Remove them with the same
   commands and `off` in place of the target.
2. **The addresses the bridge will answer for.** The bridge refuses `/api/*` and
   `/events` for any `Host` it has not been told about, which is what stops other web
   pages in your browser from reading the deck. The installer discovers the tailnet name
   and stores `AGENTDECK_PUBLIC_HOST=<machine>.<tailnet>.ts.net` (covers the `/deck`
   path) and `AGENTDECK_ALLOWED_ORIGINS=https://<machine>.<tailnet>.ts.net:9797` (the
   port form) in the LaunchAgent. If you front the bridge with something else, set those
   yourself. When they are missing the page loads, then tells you exactly which variable
   to set.

### Setting it up by hand

If you install with `AGENTDECK_CONFIGURE_TAILSCALE=off`, front the bridge with a
different TLS proxy, or want only one of the two URL forms, do the installer's two steps
yourself. Take the hostname from `tailscale status --json | grep -m1 DNSName` (drop the
trailing dot).

```bash
# 1. Tell the bridge which addresses to answer for, then reinstall so the LaunchAgent
#    carries them. Use only the line(s) for the form(s) you will publish.
AGENTDECK_PUBLIC_HOST=studio.tail1234.ts.net \
AGENTDECK_ALLOWED_ORIGINS=https://studio.tail1234.ts.net:9797 \
AGENTDECK_CONFIGURE_TAILSCALE=off ./Scripts/install.sh

# 2. Publish. Path form on the standard HTTPS port, port form on its own port, or both.
tailscale serve --bg --set-path=/deck http://127.0.0.1:9798
tailscale serve --bg --https=9797 http://127.0.0.1:9798
tailscale serve status
```

For a foreground run, put the same two variables in front of `swift run AgentDeckBridge`.
`AGENTDECK_PUBLIC_HOST` covers an address with no port; anything with a port, or without
TLS, goes in `AGENTDECK_ALLOWED_ORIGINS` as a full `scheme://host:port` origin,
comma-separated. Check the result with
`curl -s https://studio.tail1234.ts.net/deck/api/snapshot`: JSON means both steps agree,
`403 origin_rejected` means step 1 does not match the address you used. Undo with
`tailscale serve --set-path=/deck off` and `tailscale serve --https=9797 off`.

The bridge port and the Serve port must differ: Serve binds `<tailnet-ip>:9797` itself,
and a bridge on the same port fails with `EADDRINUSE`, invisibly, because `lsof` does not
attribute tailscaled's listeners (`netstat -an` does).

**A direct `IP:port` will not work** and is not worth fighting. macOS's firewall runs in
stealth mode and never prompts for a CLI binary launched from a shell, so direct
connections are dropped on every interface but loopback. Serve sidesteps that entirely.

On the iPad: Share, **Add to Home Screen** for a standalone full-screen app; then
Settings, Display & Brightness, Auto-Lock, Never; and Guided Access to pin it.

## Configuration

Runtime settings are environment variables, or flags for the first four. The installer
persists any of these that are set when it runs. A reinstall that leaves one unset keeps
the value already installed, so `AGENTDECK_REMOTE_WORKSPACE` or `AGENTDECK_MODEL` need
not be repeated; set it to an empty string to clear it.

| Environment | CLI | Default | Purpose |
|---|---|---|---|
| `AGENTDECK_PORT` | `--port` | `9798` | loopback HTTP port |
| `AGENTDECK_INTERVAL` | `--interval` | `1.0` | reconciliation poll, in seconds |
| `AGENTDECK_MODEL` | `--model` | `gemma4:12b` | heading model; `off` disables all generation |
| `AGENTDECK_NUM_CTX` | | `4096` | context window requested from Ollama; set it to match any other client of the same model, or the two make Ollama reload the model between them; a client on Ollama's OpenAI-style API, such as pi, can't send a window, so give it an Ollama model whose Modelfile sets `PARAMETER num_ctx` to the same value |
| `AGENTDECK_TITLE_MODEL` | `--title-model` | same as model | separate model for titles only |
| `AGENTDECK_NAMES` | | `all` | `all`: the model names every card; `fallback`: only cards whose Herdr title is generic (pi, Codex) |
| `AGENTDECK_TAB_TITLES` | | `on` | write accepted titles into Herdr tab labels; `off` keeps labels manual |
| `AGENTDECK_REMOTE_WORKSPACE` | | none | label of the Herdr workspace running `claude remote-control` servers; its server cards are replaced by one card per phone or claude.ai thread, and tapping one opens the thread in the Claude desktop app, or on claude.ai/code in the desktop browser if the app isn't installed |
| `AGENTDECK_FOLDER_PILLS` | | none | folders, colon-separated, that get a pill of their own named after the folder (a notes vault, say); it shows every card whose session was started in or below the folder, or has since opened a file there, whichever agent runs it; `~` is expanded and case is ignored |
| `AGENTDECK_PUBLIC_HOST` | | none | hostname a TLS proxy presents the bridge as |
| `AGENTDECK_ALLOWED_ORIGINS` | | none | further `scheme://host[:port]` origins to answer for, comma-separated |
| `AGENTDECK_PUBLIC` | | package `Public/` | directory containing `index.html` |
| `AGENTDECK_BACKGROUND_INTERVAL` | | `5` | seconds between screen reads of idle Claude and Codex panes |
| `AGENTDECK_DEBUG` | | unset | `1` logs generation decisions to stderr |

For Muse Glimmer 1.5 on Apple silicon, set `AGENTDECK_MODEL=muse-glimmer-1.5:30b-nvfp4`
with the model installed in Ollama. The bridge selects low reasoning effort and allows
512 extra tokens per request because Glimmer still reasons when thinking is disabled.
Card text limits stay the same. Each request asks Ollama to keep the model loaded for
30 minutes. The default model remains Gemma.

When Glimmer handles every field, the bridge counts cards that need work, including
those already running. It starts one request for a single card, up to two for two
or three cards, and up to four for larger batches. In-flight requests finish as the
queue shrinks. Adaptive mode allows up to 90 seconds per model request.
Status updates take priority across cards. A fresh reply interrupts the same card's
unfinished title, subtitle or older summary. AgentDeck resumes any title or subtitle
still needed after the latest status. A new prompt clears the previous status until
there is a reply. Each card can refresh its title on the first three prompts, then
after five more prompts. From prompt 12 onward, titles refresh after 16 new prompts
since the last title. Manually named sessions keep their titles.
Other models and split-model setups keep one request at a time.

Installer-only variables: `AGENTDECK_IDENTITY`, `AGENTDECK_DEST`, `AGENTDECK_PLIST`,
`AGENTDECK_LOG`, `AGENTDECK_PATH`, `AGENTDECK_LABEL`, `AGENTDECK_PUBLIC_PORT`,
`AGENTDECK_PUBLIC_PATH`, `AGENTDECK_HERDR_CONFIG_PATH`, and
`AGENTDECK_CONFIGURE_HERDR` / `AGENTDECK_CONFIGURE_TAILSCALE` (`auto`, `on`, `off`).
Overriding the label or port installs a secondary bridge that leaves the production
sidebar and routes alone unless those two are set to `on`.

Tab-title ownership is conservative: only a default-numbered tab with one detected agent
is claimed, a manual rename releases it, and ownership survives restarts in
`~/.local/state/agentdeck/tab-titles.json`.

`Public/index.html` is read from disk on every request, so HTML and CSS changes need only
a reload; Swift changes need a rebuild.

## Full Disk Access

Needed only for Claude quota in the footer. The bridge shells out to `codexbar`, which
reads Safari's cookie jar; a headless process without FDA fails with "No Claude session
key found in browser cookies". Add both to System Settings, Privacy & Security, Full Disk
Access, then restart each:

- `~/.local/bin/agentdeck-bridge`
- `CodexBar.app` (menu-bar-only, no Dock icon)

macOS keys the grant to the binary's code identity. A Developer ID signature keeps that
identity stable across rebuilds; an ad-hoc signature changes it on every build, and TCC
then drops the grant silently, so quota goes quietly stale until you re-grant it.

## Development

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
uv run python -m unittest discover -s Tests/Installer -v
```

Pinning `DEVELOPER_DIR` keeps compiler and SDK from the same Xcode; the standalone
Command Line Tools can drift to a different Swift. Browser-visible changes are tested
with an on-demand preview that never touches the installed service; see
[AGENTS.md](AGENTS.md). Heading-model evaluations and their results are under
[`Evals/subtitle`](Evals/subtitle/README.md).

`Scripts/codex-session-hook.py` recovers missing Codex session IDs when a shared
app-server inherits an obsolete Herdr pane ID. When configured as a Codex
`SessionStart` hook, it matches the rollout's cwd to a live Codex pane. Fresh
sessions use the rollout creation time; resumed sessions use the hook arrival
time and require a process launched within the preceding 30 seconds. Multiple
matching panes or a longer delay in the resume picker leave the session unlinked,
rather than attach another conversation's transcript. The hook script is used
directly and does not require rebuilding or restarting the bridge.

Security reports: see [SECURITY.md](SECURITY.md). Licence: [MIT](LICENSE).

### Laptop workspace view

The standard installation also serves `/deck2/`. It shows the same Studio agents and
metrics, with a **Laptop** AeroSpace row. The bridge reads and switches workspaces
through `ssh laptop`; configure that alias and key-based SSH access on the bridge's
host. AeroSpace must be running in the laptop's logged-in session. AgentDeck itself
stays on the Studio. Codex, Claude and Antigravity threads open on the Studio
from `/deck/` and on the laptop from `/deck2/`. If the chosen Mac is unavailable,
the page reports the failure. Both pages focus Herdr panes on the Studio.
The bridge ignores the former `AGENTDECK_PRESENCE_COMMAND` setting.

On either page, tap the **Studio** or **Laptop** label to fold the workspace row into a
strip about a third of the height, and again to open it. The strip keeps the app icons
and still switches workspaces. Each browser remembers the choice for each page.

For a preview or a custom public path, append `?aerospace=laptop` to the page URL.
The laptop row uses an AeroSpace event subscription over a persistent SSH connection
and pushes updates through the browser’s existing live stream. Focus events move
the highlight immediately, independently of the slower window-list refresh; event
revisions prevent older snapshots from rolling it back. Clicks reuse that
connection; commands run independently of background snapshot reads, and bursts of
events schedule at most one trailing read. A five-second browser check recovers missed updates. Failed
reads clear its workspace contents; failed switches show an error and never control
the Studio instead. App icons use the Studio's installed apps, with letter fallbacks.
The normal `/deck/` view continues to control the Studio.
