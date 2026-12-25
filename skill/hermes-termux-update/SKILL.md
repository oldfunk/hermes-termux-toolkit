---
name: hermes-termux-update
description: "Use when updating Hermes Agent on Termux. Official hermes update refuses on Termux and the apt package lags; use the hermes-termux toolkit (serial source build) instead. Steps, warning grades, and gateway-restart rules."
version: 1.0.0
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
hermes-termux update             # latest stable; add a tag (e.g. v1.2.3) to pin
hermes-termux update --no-switch # build + self-check only, do not switch
hermes-termux doctor             # graded self-check (see below)
hermes-termux status             # current / built / newest upstream
hermes-termux rollback           # previous release (or rollback <tag>)
hermes gateway run --quiet       # restart gateway to load new code (see rules)
```

Manual equivalent: `pkg install -y uv git curl clang rust build-essential pkg-config libjpeg-turbo libtiff libwebp libheif`, clone
`https://github.com/oldfunk/hermes-termux-toolkit.git`, link
`bin/hermes-termux.sh` to `$PREFIX/bin/hermes-termux`, then run the
commands above. Prerequisites come from the official Termux repositories
only — do not point apt at third-party mirrors.

## Procedure (agent checklist)

1. **Status first.** Run `hermes-termux status` and `hermes-termux doctor`.
   Note the current release and whether a gateway is already running.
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
   compile for minutes with a static log tail.
   Prerequisites on a fresh Termux (missing any fails mid-build):
   `uv git curl clang rust build-essential pkg-config libjpeg-turbo
   libtiff libwebp libheif` — the bootstrap installs them.
4. **Switch + restart:** run `hermes-termux update` (or the activate step
   the toolkit offers), then restart the gateway: stop the old gateway
   PID, then start `hermes gateway run --quiet`. Verify with
   `hermes-termux doctor` (9120 answering 302 to `/login` is healthy).
5. **Long builds need a heartbeat.** Launch them as a tracked background
   job with completion notification (about once a minute; widen to
   ~5 minutes if the user prefers). Never leave the user watching a
   silent terminal or prompting manually to surface results.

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
- `[WARN]` — look, non-blocking: gateway down, process not pointing at
  `current`, webapp port silent.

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
  same lock). Stop the old PID before starting the new one.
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
- Rollback is code-only. If the newer release migrated the database,
  restore the pre-upgrade backup before running the old code again.
- Restarting the gateway on a phone hosting the user's live Hermes is
  the user's call: explain the plan, then act only with their go-ahead.

## Layout (what the toolkit creates)

```
~/hermes-src/
├── releases/<tag>/      # one source tree + .venv per version
├── current -> releases/<tag>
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
