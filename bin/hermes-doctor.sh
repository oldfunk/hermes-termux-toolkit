#!/data/data/com.termux/files/usr/bin/bash
# hermes-doctor — graded self-check for a source-deploy Hermes on Termux.
#
# Prints one line per check with a severity tag:
#   [OK]      healthy / nothing to do
#   [EXPECTED] source-deploy consequence — normal, do not "fix" by reinstalling
#   [FIXABLE] config residue with a one-line `hermes config` remedy (shown)
#   [WARN]    worth looking at, non-blocking
# Exit code: 0 if no [FAIL], 1 otherwise. [EXPECTED] never fails the run.
#
# Usage: hermes-doctor.sh [--fix]   (--fix applies [FIXABLE] remedies)
set -uo pipefail

ROOT="${HERMES_SRC_ROOT:-$HOME/hermes-src}"
CURRENT="$ROOT/current"
HERMES_HOME="${HERMES_HOME:-$HOME/.hermes}"
FIX=0
[ "${1:-}" = "--fix" ] && FIX=1
FAIL=0

say() { printf '%s\n' "$*"; }
ok()   { say "[OK]       $1"; }
exp()  { say "[EXPECTED] $1"; }
fixable() { say "[FIXABLE]  $1"; }
warn() { say "[WARN]     $1"; }
fail() { say "[FAIL]     $1"; FAIL=1; }

# --- 0. install shape --------------------------------------------------------
if [ -L "$CURRENT" ] && [ -x "$CURRENT/.venv/bin/hermes" ]; then
  ver_line="$("$CURRENT/.venv/bin/hermes" --version 2>/dev/null | head -1 || true)"
  say "hermes: ${ver_line:-version output unavailable}  (${CURRENT} -> $(readlink "$CURRENT"))"
else
  fail "no source deploy at $CURRENT (expected ~/hermes-src/current -> releases/<tag>)"
  kill -0 $$ 2>/dev/null || true
fi

# --- 1. vunknown / Install method: unknown -----------------------------------
# EXPECTED on every source deploy: there is no install stamp, so the CLI
# reports vunknown + unknown. The release directory name is the real version.
if [ -L "$CURRENT" ]; then
  vout="$("$CURRENT/.venv/bin/hermes" --version 2>/dev/null || true)"
  case "$vout" in
    *vunknown*)
      exp "version shows 'vunknown' / Install method: unknown — normal for a source deploy (no install stamp); release dir $(basename "$(readlink "$CURRENT")") is authoritative" ;;
    *)
      ok "version stamp present" ;;
  esac
fi

# --- 2. install out of sync (ffmpeg/npm/ripgrep) ------------------------------
# EXPECTED false alarm: Hermes' pm.drift() only vouches for packages in its
# own store (~/.hermes/tools/facts.json). System ffmpeg/rg/npm on PATH are
# healthy but unregistered, so every CLI run warns. Do NOT run
# `hermes pm install` to silence it — that duplicates the Termux toolchain.
check_sync() {
  # Use a command that goes through full CLI init (pm.activate). `--version`
  # takes the fast startup path and never prints this warning.
  local out
  out="$("$CURRENT/.venv/bin/hermes" hooks list 2>&1 || true)"
  case "$out" in
    *"install out of sync"*)
      local sys=""
      command -v ffmpeg >/dev/null 2>&1 && sys="$sys ffmpeg=$(ffmpeg -version 2>/dev/null | head -1 | awk '{print $3}')"
      command -v rg >/dev/null 2>&1 && sys="$sys ripgrep=$(rg --version 2>/dev/null | head -1 | awk '{print $2}')"
      command -v npm >/dev/null 2>&1 && sys="$sys npm=$(npm --version 2>/dev/null)"
      exp "'install out of sync' warning — cosmetic: system tools on PATH ($sys) are fine; warning only means they are not in the Hermes pm store. Ignore it; do not run hermes pm install" ;;
    *)
      ok "no 'install out of sync' warning" ;;
  esac
}
[ -L "$CURRENT" ] && check_sync

# --- 3. nemo_relay missing ----------------------------------------------------
# EXPECTED on Termux: upstream gates nemo-relay behind
# `'android' not in platform_release` because there is no Bionic wheel
# (manylinux/musllinux only). relay_runtime falls back to a no-op host.
# ModuleNotFoundError lines for nemo_relay in logs are the known signature.
nemo_check() {
  if "$CURRENT/.venv/bin/python" -c 'import nemo_relay' >/dev/null 2>&1; then
    ok "nemo_relay importable"
  else
    exp "nemo_relay not installed — expected on Termux (no Bionic wheel; upstream marker excludes Android on purpose, relay falls back to no-op). Log lines 'No module named nemo_relay' are benign"
  fi
}
[ -L "$CURRENT" ] && nemo_check

# --- 4. hooks_auto_accept placement -------------------------------------------
# FIXABLE: hooks_auto_accept belongs at the TOP level. If it appears under
# `hooks:` or `plugins.hooks:` it is parsed as a hook *event* and warns
# "unknown hook event 'hooks_auto_accept'". Remedy via hermes config.
hooks_check() {
  local bad=""
  [ -f "$HERMES_HOME/config.yaml" ] || { warn "no config at $HERMES_HOME/config.yaml — skipping hooks placement check"; return; }
  # Nested forms: "hooks:\n  hooks_auto_accept:" or "plugins:\n  hooks:\n    hooks_auto_accept:"
  if grep -Pzo '(?s)^hooks:\s*\n\s+hooks_auto_accept:' "$HERMES_HOME/config.yaml" >/dev/null 2>&1; then
    bad="top-level hooks: block"
  elif grep -Pzo '(?s)^plugins:\s*\n(?:.*\n)*?\s+hooks:\s*\n\s+hooks_auto_accept:' "$HERMES_HOME/config.yaml" >/dev/null 2>&1; then
    bad="plugins.hooks block"
  fi
  if [ -n "$bad" ]; then
    fixable "hooks_auto_accept is nested under $bad (parsed as a hook event; warns 'unknown hook event'). Remedy: hermes config unset hooks; hermes config set hooks_auto_accept true"
    if [ "$FIX" = 1 ]; then
      hermes config unset hooks >/dev/null 2>&1 || true
      hermes config unset plugins.hooks >/dev/null 2>&1 || true
      hermes config set hooks_auto_accept true >/dev/null 2>&1 || true
      say "           applied remedy; verify with: hermes config get hooks_auto_accept"
    fi
  else
    ok "hooks_auto_accept placement clean (top-level or absent)"
  fi
}
hooks_check

# --- 5. Athena platform-plugin nag --------------------------------------------
# FIXABLE (silence): if ~/.hermes/.env sets both HF_TOKEN and GITHUB_TOKEN,
# gateway startup warns that the community 'athena' platform plugin is not
# installed. Athena is a Windows-tested local app store; installing it on a
# phone is pointless. Silence by disabling it in config.
athena_check() {
  [ -f "$HERMES_HOME/.env" ] || { ok "no .env — Athena check skipped"; return; }
  local has_hf=0 has_gh=0
  grep -q '^HF_TOKEN=.\+' "$HERMES_HOME/.env" 2>/dev/null && has_hf=1
  grep -q '^GITHUB_TOKEN=.\+' "$HERMES_HOME/.env" 2>/dev/null && has_gh=1
  if [ "$has_hf" = 1 ] && [ "$has_gh" = 1 ]; then
    if hermes config get plugins.disabled 2>/dev/null | grep -q 'athena'; then
      ok "Athena nag silenced (plugins.disabled contains athena)"
    else
      fixable "HF_TOKEN + GITHUB_TOKEN set but 'athena' platform plugin not installed (startup nag). Remedy (recommended): hermes config set plugins.disabled '[\"athena\"]'"
      if [ "$FIX" = 1 ]; then
        hermes config set plugins.disabled '["athena"]' >/dev/null 2>&1 || true
        say "           applied remedy; verify with: hermes config get plugins.disabled"
      fi
    fi
  else
    ok "Athena nag not applicable (HF_TOKEN/GITHUB_TOKEN not both set)"
  fi
}
athena_check

# --- 6. running gateway matches current ---------------------------------------
gw_pid="$(pgrep -f 'hermes_cli.main.*gateway [r]un' 2>/dev/null | head -1 || true)"
if [ -n "$gw_pid" ]; then
  cmd="$(tr '\0' ' ' < "/proc/$gw_pid/cmdline" 2>/dev/null || true)"
  case "$cmd" in
    *hermes-src/current*) ok "gateway PID $gw_pid running from current ($(basename "$(readlink "$CURRENT" 2>/dev/null || echo '?')"))" ;;
    *) warn "gateway PID $gw_pid cmdline does not reference hermes-src/current — may still run old code; restart to load the activated release" ;;
  esac
else
  warn "no gateway running (start with: hermes gateway run --quiet)"
fi

# --- 7. webapp port (informational) -------------------------------------------
if curl -s -o /dev/null --max-time 5 http://127.0.0.1:9120/ 2>/dev/null; then
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 http://127.0.0.1:9120/ 2>/dev/null || echo '?')"
  ok "webapp http://127.0.0.1:9120 -> $code (302 to /login is healthy)"
else
  warn "webapp port 9120 not answering (webapp.enabled may be off, or gateway starting)"
fi

say "---"
if [ "$FAIL" = 1 ]; then
  say "doctor: FAIL (see [FAIL] lines above)"
  exit 1
fi
say "doctor: PASS ([EXPECTED] lines are normal for a Termux source deploy)"
exit 0
