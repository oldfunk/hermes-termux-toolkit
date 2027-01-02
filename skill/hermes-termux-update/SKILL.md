---
name: hermes-termux-update
description: "Use when updating Hermes Agent on Termux. Official hermes update refuses on Termux and the apt package lags; use the hermes-termux toolkit (serial source build) instead. Steps, warning grades, and version-aware gateway-restart rules."
version: 1.2.0
author: hermes-termux-toolkit
license: MIT
platforms: [android]
metadata:
  hermes:
    tags: [hermes, termux, android, updates, source-build]
---

# Updating Hermes Agent on Termux (source build)

## When to use

- `hermes update` refuses on Termux, or the `hermes-agent` apt package is
  behind the version you need.
- You want to install/update Hermes on a fresh Termux phone without doing
  the source build by hand.
- The user runs Hermes on Termux and asks to update or self-check it.

Do not use this when the official path already works on the device
(`hermes update` succeeds, or `pkg upgrade hermes-agent` gives the version
you need). Prefer the official path whenever it works.

## The one command

```bash
curl -fsSL https://raw.githubusercontent.com/oldfunk/hermes-termux-toolkit/main/install.sh | bash
hermes-termux install            # first install (same engine as update)
hermes-termux update             # latest stable; auto-restarts gateway and wakes this chat (HERMES_SESSION_ID)
hermes-termux update --no-switch # build + self-check only, do not switch
hermes-termux update --no-restart-gateway  # switch but leave the running gateway alone
hermes-termux update --no-wake-session     # restart but do not wake the chat
hermes-termux wake-session       # resume a session after a manual restart (default: $HERMES_SESSION_ID)
hermes-termux doctor             # graded self-check (see below)
hermes-termux status             # current / built / newest upstream / gateway loaded version
hermes-termux rollback           # previous release (or rollback <tag>)
hermes-termux restart-gateway    # version-aware gateway restart (official CLI); --wake-session ID resumes after
```

Manual equivalent: `pkg install -y uv git curl clang rust build-essential pkg-config libjpeg-turbo libtiff libwebp libheif`, clone
`https://github.com/oldfunk/hermes-termux-toolkit.git`, link
`bin/hermes-termux.sh` to `$PREFIX/bin/hermes-termux`, then run the
commands above. Prerequisites come from the official Termux repositories
only — do not point apt at third-party mirrors.

## Procedure (agent checklist)

1. **Status first.** Run `hermes-termux status` and `hermes-termux doctor`.
   Note the current release, the gateway's *loaded* release, and whether
   `--idle-exit` is enabled.
2. **Back up before first switch to a new major version** (migrations are
   one-way; the old code may not read a migrated database):
   ```bash
   tar -czf ~/hermes-backups/hermes-home-pre-$(date +%Y%m%d).tar.gz \
     -C ~ --exclude=.hermes/cache --exclude=.hermes/installs \
          --exclude=.hermes/logs --exclude=.hermes/audio_cache \
          --exclude=.hermes/image_cache .hermes
   ```
   The update engine itself builds code only and never touches `~/.hermes`.
3. **Build without switching:** `hermes-termux update --no-switch`
   (add a tag to pin one). A cold serial build takes a long time on a
   phone — tens of minutes on a recent device, longer on old hardware.
   Slow is certain and normal; never promise an ETA from another phone's
   numbers. Judge progress by the live build process and the toolkit's
   progress line, not by log growth alone: a single Rust crate can
   compile for minutes with a static log tail. Non-TTY runs emit a
   `download: X MB (+Y MB/s)` line every 30 s so a ~120 MB download is
   not mistaken for a hang.
   Prerequisites on a fresh Termux (missing any fails mid-build):
   `uv git curl clang rust build-essential pkg-config libjpeg-turbo
   libtiff libwebp libheif` — the bootstrap installs them.
4. **Switch + auto-restart + wake:** run `hermes-termux update`. After a successful switch it restarts the gateway by default; if `HERMES_SESSION_ID` is set (true inside a Hermes chat) it also spawns a detached wake helper so the current chat resumes automatically after the restart (see "Self-update from a live chat" below). Activation records `~/hermes-src/previous`
   and prints the gateway's loaded-vs-current state. If you only want to switch, add `--no-restart-gateway` and restart later with `hermes-termux restart-gateway` (prefer from a plain Termux shell — restarting ends live chat turns). Verify with `hermes-termux status` and
   `hermes-termux doctor`: the gateway's loaded release (from the process's `HERMES_RELEASE` or `/proc/<pid>/maps`) must equal `current`, and `9120` answers 302 to `/login`.
   See "Version-aware gateway restart" below for why the old kill recipe is wrong.
5. **Long builds need a heartbeat.** Launch them as a tracked background
   job with completion notification (about once a minute; widen to
   ~5 minutes if the user prefers). Never leave the user watching a
   silent terminal or prompting manually to surface results.

## Version-aware gateway restart (newer Hermes, v1.1.2+)

The old rule "stop the old gateway PID, then start `hermes gateway run --quiet`"
was written for older Hermes and is **wrong for newer versions**:

- `$PREFIX/bin/hermes` always execs `current/.venv/bin/python`, so a daemon booted before an update still shows `hermes-src/current` in `ps`/argv even though it has the old release mapped in memory. Check `/proc/<pid>/maps` (`releases/vX.Y.Z`) to know what code is actually loaded. The wrapper also exports `HERMES_RELEASE`, and `gw_release` reads it from `/proc/<pid>/environ` first, which is more reliable when the release has no native extension mapped.
- The gateway spawns an owner-death `process_supervisor.sh`: when the daemon
  dies, it reaps the process groups registered to it. Killing the old PID
  from inside a Hermes chat session therefore kills the agent's own restart
  script (orphan recovery) and interrupts the turn. Use
  `hermes gateway restart --detach -y`, which performs a planned stop and a
  detached replacement without two gateways.
- Clients that auto-start a gateway pass `--idle-exit` (default
  `gateway.unmanaged_idle_exit_seconds: 600`); once idle, the daemon and its
  webapp retire. Set `hermes config set gateway.unmanaged_idle_exit_seconds 0`
  to keep it resident. The running daemon reads this key dynamically, so no
  extra kill is needed.
- `hermes-termux restart-gateway` handles both: it sets the config to `0`
  (unless `--keep-idle-exit`), calls `hermes gateway restart --detach -y`,
  then prints all gateway PIDs with their loaded releases and the webapp code.
  `--dry-run` prints the plan without touching processes.

## Self-update from a live chat (auto-restart + wake)

`hermes-termux update` is now self-contained for an AI running inside Hermes:

- After a successful switch it restarts the gateway by default (no extra flag).
- When `HERMES_SESSION_ID` is set — it is set in every Hermes chat tool environment — it starts `hermes-wake-session.sh` with `setsid` *before* the restart, with the current gateway PIDs as `--old-pids`. The helper survives the old gateway's owner-death supervisor, waits until those PIDs are gone and the new gateway is healthy, runs `hermes sessions discard <id> -y` (a no-op for a planned restart; clears a crash-fenced unknown admission), then runs:
  `hermes chat --resume <id> -Q -q "<wake prompt>"`
  That CLI call is gateway-backed (`prompt.submit`), so the turn runs in the same session; the Desktop/Web client sees the continuation and the user does not have to resend.
- Default wake prompt: `【自动续跑】网关已重启到 <tag>；请先运行 hermes-termux status 和 hermes-termux doctor 确认，然后继续之前被中断的任务并向用户汇报。不要再次重启网关。` Override with `--wake-prompt "..."`; the prompt must be self-contained and must not trigger another update/restart.
- Logs: `~/hermes-src/logs/wake-session.log`. The helper exits non-zero if the gateway never becomes healthy within 180 s.
- Opt out: `--no-restart-gateway` (switch only; gateway keeps old code) or `--no-wake-session` (restart without resuming the chat). `--wake-session` / `--wake-session=<id>` forces/names the session; `--dry-run` prints the plan (version, switch, restart, wake) without building.
- Manual restarts can use the same helper: `hermes-termux restart-gateway --wake-session "$HERMES_SESSION_ID"` or after the fact `hermes-termux wake-session [id]`.
- Before running an auto-restarting update from a chat, tell the user the current turn will be interrupted and a continuation turn will arrive automatically — do not resend the old request or start a second update.

## Warning grades — read before "fixing" anything

`hermes-termux doctor` grades findings. Do not reinstall to chase these:

- `[EXPECTED]` — normal for a source deploy, not a fault:
  - `hermes --version` shows `vunknown` / `Install method: unknown`
    (no install stamp; the release directory name is the version).
  - `install out of sync (ffmpeg/npm/ripgrep)` — cosmetic. The tools exist
    on the system PATH; the banner only means they are not registered in
    Hermes' own tool store. Do **not** run `hermes pm install` to silence
    it; that duplicates the Termux toolchain.
  - `No module named 'nemo_relay'` in logs — expected on Termux (no
    Bionic wheel exists; upstream excludes Android on purpose and the
    relay falls back to a no-op). Benign.
- `[FIXABLE]` — config residue; run `hermes-termux doctor --fix` or the
  one-line remedy doctor prints:
  - `unknown hook event 'hooks_auto_accept'` — the key is nested in the
    wrong place in `config.yaml`. It belongs at the top level; doctor
    moves it. Edit config only via `hermes config set/unset`, then read
    back with `hermes config get`.
  - Athena platform-plugin startup nag (fires when `.env` sets both
    `HF_TOKEN` and `GITHUB_TOKEN`) — silence with
    `plugins.disabled: [athena]`; do not install that plugin on a phone.
  - On-demand `--idle-exit` retirement — set
    `gateway.unmanaged_idle_exit_seconds: 0` via `hermes config set`; no
    restart needed.
- `[WARN]` — look, non-blocking: gateway down, loaded release stale vs
  `current`, more than one gateway, webapp port silent.

Note: `--version` takes a fast path and never prints the
`install out of sync` banner. Probe with `hermes hooks list` or doctor
instead of concluding "clean" from `--version` alone.

## Hard rules

- **Concurrency stays serial (1) by default.** `--fast` (2) is refused
  unless phantom-process monitoring is off
  (`settings_enable_monitor_phantom_procs=false`, e.g. the developer-options
  child-process toggle). With monitoring on, parallel builds risk a
  silent SIGKILL (no log line, half-built tree); never default to 4-way.
  The script never changes system settings for you.
- **Never run two gateways** against the same `~/.hermes` (same port,
  same lock). Let `hermes-termux restart-gateway` / Hermes' own CLI replace
  the owner; never hand-kill the old PID from a Hermes chat session.
- **Never overwrite the apt-owned tree** if Hermes was installed from the
  package and is running from there; build side-by-side under
  `~/hermes-src/releases/<tag>` and switch `current` last.
- **Do not `pip install` into the Hermes venv or the apt tree.** The
  toolkit builds its own venv per release; keep it self-contained.
- **Under `set -o pipefail`, never pipe verbose output into `head`**
  (`hermes --version | head`, `tar -tzf <big> | head -1`): SIGPIPE
  (exit 141) kills the script after the real work succeeded. Capture to
  a temp file first, then read the head from the file.
- **Always `curl -f` with progress meters** (`curl -#f`): without `-f` a
  404 page is saved as the payload and fails later with a confusing
  message.
- Pre-GKI devices (old kernels without `android` in the release string)
  slip through upstream's native-wheel markers. The toolkit detects this
  and guards the markers before building; if you build by hand, add
  `sys_platform != 'android'` to the linux wheel markers first.
- Rollback is code-only. `~/hermes-src/previous` records the last active
  release so `hermes-termux rollback` picks it deterministically; if the
  newer release migrated the database, restore the pre-upgrade backup
  before running the old code again.
- The user explicitly asked for auto-restart + auto-wake on
  `hermes-termux update`; still announce the restart before running it.
  Use `--no-restart-gateway` to opt out for a specific run; standalone
  `hermes-termux restart-gateway` remains the user's call.

## Layout (what the toolkit creates)

```
~/hermes-src/
├── releases/<tag>/      # one source tree + .venv per version
├── current -> releases/<tag>
├── previous             # last active tag, for deterministic rollback
└── logs/
$PREFIX/bin/hermes       # wrapper: exec current/.venv/bin/python -m hermes_cli.main "$@"
~/.hermes/               # user data, untouched by the toolkit
```

The wrapper's `python -m hermes_cli.main` shape is load-bearing: Termux
autostart helpers look for that argv to decide whether the gateway is
already running. Do not replace it with a plain symlink.

## Verify the skill itself resolves on Termux

Termux CPython reports `sys.platform == "android"`, so frontmatter must
include `platforms: [android]` or the skill stays hidden from
`hermes skills list` on the phone. After copying this file to
`~/.hermes/skills/hermes-termux-update/SKILL.md`, confirm it lists.
