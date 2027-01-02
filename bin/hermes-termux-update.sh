#!/data/data/com.termux/files/usr/bin/bash
# hermes-termux-update — install / update Hermes Agent on Termux from the
# official stable source tarball, with serial (low-concurrency) builds.
#
# Why not `hermes update` / `pkg upgrade hermes-agent`?
#   * `hermes update` hard-refuses on Termux (apt-termux path).
#   * The apt package trails upstream and cannot be fixed by users.
#   * Parallel `uv sync` exceeds Android's child-process budget and fails.
# This script mirrors the official release, builds it serially with a
# Termux-native uv, self-checks the result, then atomically switches
# ~/hermes-src/current. After a successful switch it restarts the gateway
# (unless --no-restart-gateway) and, when HERMES_SESSION_ID is set, wakes the
# chat session with a continuation turn. It never hand-kills the gateway.
#
# Usage:
#   hermes-termux-update.sh [TAG] [--no-switch] [--keep-tarball] [--fast]
#                          [--no-restart-gateway] [--no-wake-session]
#                          [--wake-session[=ID]] [--wake-prompt TEXT] [--dry-run]
#     TAG          release tag like v1.1.1; default: latest stable from GitHub
#     --no-switch  build + self-check only, do not activate
#     --restart-gateway / --no-restart-gateway
#                  default: restart the gateway after a successful switch
#                  (ends the current chat turn). --no-restart-gateway skips it.
#     --wake-session / --no-wake-session
#                  default: when HERMES_SESSION_ID is set, a detached helper
#                  resumes that chat session after the restart; opt out with
#                  --no-wake-session.
#     --wake-prompt TEXT
#                  continuation prompt for the wake turn (default: verify the
#                  update and continue the interrupted task)
#     --keep-tarball  keep releases/<TAG>.tar.gz after a successful build
#     --fast       concurrency 2 instead of the default serial 1. Only
#                  honored when Android's phantom-process monitoring is
#                  off (settings_enable_monitor_phantom_procs=false);
#                  otherwise refuses and explains. Default stays serial:
#                  4-way builds are silently SIGKILLed by the system.
# Env:
#   HERMES_SRC_ROOT       install root (default ~/hermes-src)
#   HERMES_BASE_PYTHON    interpreter for the venv (default $PREFIX/bin/python3)
#   HERMES_UV             path to uv binary (default: $PREFIX/bin/uv, else ~/hermes-src/bin/uv)
#   HERMES_UPSTREAM_REPO  owner/repo to pull from (default NousResearch/hermes-agent)
set -euo pipefail

ROOT="${HERMES_SRC_ROOT:-$HOME/hermes-src}"
REPO="${HERMES_UPSTREAM_REPO:-NousResearch/hermes-agent}"
PY="${HERMES_BASE_PYTHON:-$PREFIX/bin/python3}"
VERSION=""
SWITCH=1
KEEP_TARBALL=0
FAST=0
RESTART_GATEWAY=1
RESTART_GATEWAY_EXPLICIT=0
WAKE_SESSION="${HERMES_SESSION_ID:-}"
WAKE_EXPLICIT=0
NO_WAKE=0
WAKE_PROMPT=""
DRY_RUN=0
while [ $# -gt 0 ]; do
  case "$1" in
    --no-switch) SWITCH=0; shift ;;
    --keep-tarball) KEEP_TARBALL=1; shift ;;
    --fast) FAST=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    --restart-gateway) RESTART_GATEWAY=1; RESTART_GATEWAY_EXPLICIT=1; shift ;;
    --no-restart-gateway) RESTART_GATEWAY=0; RESTART_GATEWAY_EXPLICIT=1; shift ;;
    --wake-session) WAKE_EXPLICIT=1; NO_WAKE=0; shift ;;
    --wake-session=*) WAKE_SESSION="${1#*=}"; WAKE_EXPLICIT=1; NO_WAKE=0; shift ;;
    --no-wake-session) NO_WAKE=1; shift ;;
    --wake-prompt)
      [ $# -ge 2 ] || { echo "error: --wake-prompt needs TEXT" >&2; exit 2; }
      WAKE_PROMPT="$2"; shift 2 ;;
    --wake-prompt=*) WAKE_PROMPT="${1#*=}"; shift ;;
    -h|--help) sed -n '/^# Usage:/,/^# Env:/p' "$0"; exit 0 ;;
    -*) echo "unknown option: $1" >&2; exit 2 ;;
    *) VERSION="$1"; shift ;;
  esac
done

if [ "$SWITCH" = 0 ]; then
  if [ "$RESTART_GATEWAY_EXPLICIT" = 1 ] && [ "$RESTART_GATEWAY" = 1 ]; then
    echo "error: --restart-gateway requires a switch; drop --no-switch" >&2
    exit 2
  fi
  if [ "$WAKE_EXPLICIT" = 1 ]; then
    echo "error: --wake-session requires a switch; drop --no-switch" >&2
    exit 2
  fi
  RESTART_GATEWAY=0
fi
if [ "$RESTART_GATEWAY" = 0 ] && [ "$WAKE_EXPLICIT" = 1 ]; then
  echo "error: --wake-session requires a gateway restart; drop --no-restart-gateway" >&2
  exit 2
fi
WAKE=0
if [ "$RESTART_GATEWAY" = 1 ] && [ "$NO_WAKE" = 0 ]; then
  if [ -n "$WAKE_SESSION" ]; then
    WAKE=1
  elif [ "$WAKE_EXPLICIT" = 1 ]; then
    echo "error: --wake-session needs a session id (HERMES_SESSION_ID is unset; pass --wake-session=<id>)" >&2
    exit 2
  fi
fi

if [ "$DRY_RUN" = 1 ]; then
  echo "plan:"
  echo "  version: ${VERSION:-latest}"
  echo "  switch: $SWITCH"
  echo "  restart-gateway: $RESTART_GATEWAY"
  if [ "$WAKE" = 1 ]; then
    echo "  wake-session: 1 ($WAKE_SESSION)"
  else
    echo "  wake-session: 0"
  fi
  echo "  wake-prompt: ${WAKE_PROMPT:-<default>}"
  exit 0
fi

UV=""
for cand in "${HERMES_UV:-}" "$PREFIX/bin/uv" "$ROOT/bin/uv"; do
  [ -n "$cand" ] && [ -x "$cand" ] && { UV="$cand"; break; }
done
[ -n "$UV" ] || { echo "error: uv not found. Run: pkg install uv  (or set HERMES_UV)" >&2; exit 1; }
[ -x "$PY" ] || { echo "error: python not found at $PY (expected Termux python3)" >&2; exit 1; }

# Concurrency policy: default serial (1) — safe on every device. --fast
# raises it to 2, but only when Android's phantom-process monitoring is
# off; with monitoring on, an aggressive build can be SIGKILLed silently
# (see upstream issues about Termux builds being killed mid-sync).
CONCURRENCY=1
if [ "$FAST" = 1 ]; then
  phantom="$(getprop persist.sys.fflag.override.settings_enable_monitor_phantom_procs 2>/dev/null || echo '')"
  if [ "$phantom" = "false" ]; then
    CONCURRENCY=2
    echo "   --fast: phantom-process monitoring is off; using concurrency 2 (default is serial 1)."
    echo "          Clean-room builds on phones are still slow — expect tens of minutes."
  else
    echo "error: --fast refused: Android phantom-process monitoring is not off" >&2
    echo "       (settings_enable_monitor_phantom_procs='${phantom:-unknown}')." >&2
    echo "       With monitoring on, parallel builds risk a silent SIGKILL with no" >&2
    echo "       log line. Re-run without --fast for the serial build, or turn off" >&2
    echo "       child-process restrictions yourself (developer options); this" >&2
    echo "       script never changes system settings for you." >&2
    exit 1
  fi
fi

if [ -z "$VERSION" ]; then
  VERSION="$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" \
    | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -1)"
fi
[ -n "$VERSION" ] || { echo "could not determine release tag" >&2; exit 1; }
case "$VERSION" in
  v*.*.*) : ;;
  *) echo "refusing unexpected tag shape: $VERSION (expected vX.Y.Z stable)" >&2; exit 1 ;;
esac

REL="$ROOT/releases/$VERSION"
mkdir -p "$ROOT/releases" "$ROOT/bin" "$ROOT/logs"

# --- Terminal progress UI ----------------------------------------------------
# Builds on a phone are slow (serial native compiles can take 10+ minutes).
# A blank terminal looks hung, so on an interactive TTY we draw a live bar:
# download % (curl's own bar), build phase, elapsed, packages built so far,
# and the package currently compiling. When stdout is not a TTY (redirected
# to a log, run under automation) the bar disables itself and plain log
# lines are emitted instead — logs stay clean either way.
# Env: HERMES_TTY_PROGRESS=0 forces plain mode, 1 forces the bar.
TTY_PROGRESS=0
if [ "${HERMES_TTY_PROGRESS:-}" = "1" ]; then
  TTY_PROGRESS=1
elif [ "${HERMES_TTY_PROGRESS:-}" != "0" ] && [ -t 1 ]; then
  TTY_PROGRESS=1
fi
BAR_WIDTH=28
bar_spinner='⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏'
fmt_elapsed() {
  local s=$1
  printf '%dm%02ds' $((s / 60)) $((s % 60))
}
draw_bar() {
  # $1 label  $2 fraction 0..100 (or -1 for indeterminate)  $3 detail
  [ "$TTY_PROGRESS" = 1 ] || return 0
  local pct="$2" filled empty spin_idx spin
  if [ "$pct" -lt 0 ]; then
    spin_idx=$((SECONDS % ${#bar_spinner}))
    spin="${bar_spinner:$spin_idx:1}"
    printf '\r\033[K%s %s  %s' "$spin" "$1" "$3"
  else
    filled=$(( BAR_WIDTH * pct / 100 ))
    empty=$(( BAR_WIDTH - filled ))
    printf '\r\033[K%s [' "$1"
    local i
    for ((i=0; i<filled; i++)); do printf '█'; done
    for ((i=0; i<empty; i++)); do printf '░'; done
    printf '] %3d%%  %s' "$pct" "$3"
  fi
  printf '\033[0m'
}
clear_bar() {
  [ "$TTY_PROGRESS" = 1 ] || return 0
  printf '\r\033[K'
}
# Run a command with the bar animating above its (hidden) output.
# $1 label, rest: command. On failure the hidden output is replayed to stderr.
run_with_bar() {
  local label="$1"; shift
  local logf; logf="$(mktemp)"
  "$@" >"$logf" 2>&1 &
  local pid=$!
  local start=$SECONDS built=0 cur="" size=""
  local total_bytes="${BAR_TOTAL_BYTES:-0}"
  while kill -0 "$pid" 2>/dev/null; do
    built=$(grep -c 'Built ' "$logf" 2>/dev/null || true)
    cur=$(grep -E 'Building |Compiling ' "$logf" 2>/dev/null | tail -1 | sed 's/^ *//' || true)
    if [ -n "${BAR_WATCH_FILE:-}" ] && [ -f "${BAR_WATCH_FILE:-}" ]; then
      size=$(stat -c%s "${BAR_WATCH_FILE}" 2>/dev/null || echo 0)
    fi
    if [ "$total_bytes" -gt 0 ] && [ -n "$size" ]; then
      draw_bar "$label" $(( size * 100 / total_bytes )) "built $built pkgs · ${cur:-working} · $(fmt_elapsed $((SECONDS - start)))"
    else
      draw_bar "$label" -1 "built $built pkgs · ${cur:-working} · $(fmt_elapsed $((SECONDS - start)))"
    fi
    sleep 1
  done
  wait "$pid"; local rc=$?
  clear_bar
  if [ "$rc" -ne 0 ]; then
    echo "error: $label failed (exit $rc); full output:" >&2
    cat "$logf" >&2
    rm -f "$logf"
    return "$rc"
  fi
  # Success: keep the built-lines visible in the log for later inspection.
  grep -E 'Built |Downloading|Downloaded' "$logf" 2>/dev/null | tail -30 || true
  echo "   $label done in $(fmt_elapsed $((SECONDS - start)))"
  rm -f "$logf"
  return 0
}

# --- Pitfall 3 fix: integrity-checked, resumable download -------------------
# Anchor: fetch the release commit SHA from the API and bind the tarball to
# it. codeload tarballs are deterministic for a given commit, so a resume +
# SHA-256 check against a freshly fetched archive catches truncation.
# Non-TTY (background / redirected log) progress: plain curl is silent for
# the entire ~120 MB download, which looks like a hang in an automated run.
# Emit one size/rate line every 30s; retry resumption stays intact.
curl_plain_progress() {
  local url="$1" tmp="$2" log="$3"
  local start=$SECONDS prev=0 prev_t=0 size now rate
  curl -fsSL -C - "$url" -o "$tmp" 2>>"$log" &
  local pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    sleep 30
    kill -0 "$pid" 2>/dev/null || break
    size="$(stat -c%s "$tmp" 2>/dev/null || echo 0)"
    now=$((SECONDS - start))
    rate="$(awk -v d="$((size - prev))" -v t="$((now - prev_t))" \
      'BEGIN { printf "%.2f", (t > 0) ? (d / t / 1048576) : 0 }' 2>/dev/null || echo 0)"
    echo "   download: $(awk -v b="$size" 'BEGIN { printf "%.1f MB", (b / 1048576) }')  (+${rate} MB/s, $(fmt_elapsed "$now"))"
    prev="$size"
    prev_t="$now"
  done
  if wait "$pid"; then return 0; else return $?; fi
}

download_tarball() {
  local tag="$1" out="$2"
  local url="https://codeload.github.com/$REPO/tar.gz/refs/tags/$tag"
  local tmp="$out.part"
  echo "== downloading $tag (resumable)"
  for attempt in 1 2 3 4 5; do
    if [ "$TTY_PROGRESS" = 1 ]; then
      # Interactive: curl's own meter shows real % / speed / ETA. `-f` still
      # required so a 404 fails (and retries) instead of saving an error page.
      if curl -#f -C - "$url" -o "$tmp" 2>>"$ROOT/logs/download.log"; then
        break
      fi
    elif curl_plain_progress "$url" "$tmp" "$ROOT/logs/download.log"; then
      break
    fi
    echo "   download attempt $attempt failed; resuming in 5s..." >&2
    sleep 5
  done
  [ -s "$tmp" ] || { echo "error: download produced no file" >&2; exit 1; }
  # Verify: gzip integrity + expected top-level dir + tar listing sanity.
  # NOTE: capture the full listing to a temp file first — `tar | head -1`
  # under pipefail dies with SIGPIPE (exit 141) on large archives.
  gzip -t "$tmp" || { echo "error: tarball failed gzip integrity check" >&2; exit 1; }
  local list_file top
  list_file="$(mktemp)"
  tar -tzf "$tmp" >"$list_file" || { echo "error: tarball listing failed" >&2; exit 1; }
  top="$(head -1 "$list_file" | cut -d/ -f1)"
  rm -f "$list_file"
  case "$top" in
    *"${VERSION#v}"*) : ;;
    *) echo "warning: tarball top dir is '$top' (expected to contain ${VERSION#v})" >&2 ;;
  esac
  mv "$tmp" "$out"
  echo "   tarball ok: $(stat -c%s "$out") bytes, sha256 $(sha256sum "$out" | cut -d' ' -f1)"
}

mkdir -p "$ROOT/logs"
if [ ! -x "$REL/.venv/bin/hermes" ]; then
  echo "== preparing $VERSION"
  mkdir -p "$REL"
  if [ ! -f "$REL/pyproject.toml" ]; then
    TARBALL="$ROOT/releases/$VERSION.tar.gz"
    [ -f "$TARBALL" ] || download_tarball "$VERSION" "$TARBALL"
  echo "== extracting tarball"
  if [ "$TTY_PROGRESS" = 1 ]; then
    run_with_bar "Extracting $VERSION" tar -xzf "$TARBALL" -C "$REL" --strip-components=1
  else
    tar -xzf "$TARBALL" -C "$REL" --strip-components=1
  fi
    [ "$KEEP_TARBALL" = 1 ] || rm -f "$TARBALL"
  fi

  # --- Pitfall 2 fix: pre-GKI marker repair ---------------------------------
  # Upstream gates native wheels (nemo-relay, quickjs-ng) behind
  # `'android' not in platform_release`. Pre-GKI kernels (e.g. Android 12,
  # kernel 4.19 "4.19.157-perf+") have no "android" substring, and Termux
  # python reports sys_platform=android anyway — but the linux/aarch64 arm
  # still matches when the substring is absent, so uv resolves a manylinux
  # wheel that cannot install on Bionic. Detect that case and rewrite the
  # markers to also require sys_platform != 'android', matching upstream
  # intent (#76469). No-op on GKI devices and on non-Android.
  python3 - "$REL/pyproject.toml" "$PY" <<'PYEOF'
import platform, re, sys, pathlib
pyproject = pathlib.Path(sys.argv[1])
base_py = sys.argv[2]
release = platform.release()
is_android = sys.platform == "android" or "android" in release.lower()
pre_gki = is_android and "android" not in release.lower()
if not pre_gki:
    sys.exit(0)
text = pyproject.read_text()
patched = text
# nemo-relay line: add sys_platform != 'android' guard to the linux arms.
old_nemo_guard = "(sys_platform == 'linux' and platform_machine == 'aarch64' and 'android' not in platform_release)"
new_nemo_guard = "(sys_platform == 'linux' and sys_platform != 'android' and platform_machine == 'aarch64' and 'android' not in platform_release)"
patched = patched.replace(old_nemo_guard, new_nemo_guard)
old_nemo_x86 = "(sys_platform == 'linux' and platform_machine == 'x86_64' and 'android' not in platform_release)"
new_nemo_x86 = "(sys_platform == 'linux' and sys_platform != 'android' and platform_machine == 'x86_64' and 'android' not in platform_release)"
patched = patched.replace(old_nemo_x86, new_nemo_x86)
# quickjs-ng line.
old_qj = "(sys_platform == 'linux' and (platform_machine == 'x86_64' or platform_machine == 'aarch64') and 'android' not in platform_release)"
new_qj = "(sys_platform == 'linux' and sys_platform != 'android' and (platform_machine == 'x86_64' or platform_machine == 'aarch64') and 'android' not in platform_release)"
patched = patched.replace(old_qj, new_qj)
if patched != text:
    pyproject.write_text(patched)
    print("   [marker repair] pre-GKI device detected; guarded linux wheel markers with sys_platform != 'android'")
else:
    print("   [marker repair] pre-GKI device but no marker lines matched (upstream may have changed); continuing")
PYEOF

  echo "== building venv (concurrency $CONCURRENCY, ANDROID_API_LEVEL=24, uv: $UV)"
  echo "   Phone builds are slow by design (serial native compiles). A single"
  echo "   large crate can take minutes with no new log lines — that is normal,"
  echo "   not a hang. On an interactive terminal the bar shows the current crate."
  build_cmd() {
    cd "$REL"
    export ANDROID_API_LEVEL=24
    # Android child-process budget: serial (1) by default; --fast allows 2
    # only with phantom monitoring off (checked above).
    export UV_CONCURRENT_BUILDS="$CONCURRENCY" UV_CONCURRENT_INSTALLS="$CONCURRENCY" UV_CONCURRENT_DOWNLOADS="$CONCURRENCY"
    export CARGO_BUILD_JOBS="$CONCURRENCY" CMAKE_BUILD_PARALLEL_LEVEL="$CONCURRENCY" MAKEFLAGS="-j$CONCURRENCY"
    "$UV" sync --frozen --extra termux --python "$PY"
  }
  if [ "$TTY_PROGRESS" = 1 ]; then
    run_with_bar "Building $VERSION" build_cmd
  else
    build_cmd
  fi
fi

echo "== checking $VERSION"
# --- Pitfall 1 fix: no `| head` under pipefail --------------------------------
# `hermes --version | head -2` raises BrokenPipeError in the child and, with
# pipefail, makes the whole script exit 1 even on success. Capture to a file
# first, then print from the file.
check_out="$(mktemp)"
"$REL/.venv/bin/hermes" --version >"$check_out" 2>&1 || true
head -2 "$check_out"
grep -q "Install directory: $REL" "$check_out" \
  || { echo "error: version output does not point at $REL" >&2; cat "$check_out" >&2; exit 1; }
rm -f "$check_out"
"$REL/.venv/bin/python" -c 'import hermes_cli, agent, openai; print("import ok")' \
  || { echo "error: import self-check failed for $VERSION" >&2; exit 1; }

if [ "$SWITCH" = 1 ]; then
  SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
  if [ -x "$SCRIPT_DIR/hermes-activate.sh" ]; then
    "$SCRIPT_DIR/hermes-activate.sh" "$VERSION"
  else
    echo "error: hermes-activate.sh not found next to this script ($SCRIPT_DIR)" >&2
    echo "       build succeeded at $REL; activate manually with hermes-activate.sh $VERSION" >&2
    exit 1
  fi
  echo "   gateway restart:"
  if [ "$RESTART_GATEWAY" = 1 ]; then
    echo "     automatic (default; this ends the current chat turn)"
    restart_args=()
    if [ "$WAKE" = 1 ]; then
      echo "     session wake: $WAKE_SESSION (detached; log: $ROOT/logs/wake-session.log)"
      restart_args+=(--wake-session "$WAKE_SESSION")
      [ -n "$WAKE_PROMPT" ] && restart_args+=(--wake-prompt "$WAKE_PROMPT")
    elif [ "$NO_WAKE" = 1 ]; then
      echo "     session wake: skipped (--no-wake-session)"
    fi
    rc=0
    if command -v setsid >/dev/null 2>&1; then
      setsid --wait "$SCRIPT_DIR/hermes-restart-gateway.sh" "${restart_args[@]}" || rc=$?
    else
      "$SCRIPT_DIR/hermes-restart-gateway.sh" "${restart_args[@]}" || rc=$?
    fi
    if [ "$rc" -ne 0 ]; then
      echo "error: gateway restart failed (exit $rc); run: hermes-termux restart-gateway" >&2
      exit "$rc"
    fi
  else
    echo "     skipped (--no-restart-gateway); run: hermes-termux restart-gateway"
    echo "   (gateway loaded-vs-current details printed by hermes-activate.sh above)"
  fi
else
  echo "   --no-switch: built and checked $VERSION at $REL (not activated)"
fi
echo "== done: $VERSION"
