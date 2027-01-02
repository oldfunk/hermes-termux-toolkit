#!/data/data/com.termux/files/usr/bin/bash
# hermes-restart-gateway — version-aware gateway restart via Hermes' own CLI.
#
# Why not `kill <old pid>; hermes gateway run --quiet` (the old recipe)?
# On newer Hermes (v1.1.2+) the gateway spawns an owner-death
# `process_supervisor.sh` that reaps registered tool process groups when the
# daemon exits. Killing the old gateway from inside a Hermes chat session
# therefore kills the agent's own restart script (orphan recovery) and
# interrupts the turn. `hermes gateway restart --detach -y` does a planned
# stop plus a detached replacement without running two gateways.
#
# Also disables `--idle-exit` retirement via config first: clients that
# auto-start a gateway pass `--idle-exit` (600 s idle -> daemon and webapp
# exit), and `gateway.unmanaged_idle_exit_seconds: 0` is read dynamically by
# the running daemon, so no extra kill is needed.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=hermes-gw-lib.sh
source "$SCRIPT_DIR/hermes-gw-lib.sh"

DRY=0
KEEP_IDLE=0
WAKE_SESSION=""
WAKE_PROMPT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1; shift ;;
    --keep-idle-exit) KEEP_IDLE=1; shift ;;
    --wake-session)
      [ $# -ge 2 ] || { echo "error: --wake-session needs an ID" >&2; exit 2; }
      WAKE_SESSION="$2"; shift 2 ;;
    --wake-session=*) WAKE_SESSION="${1#*=}"; shift ;;
    --wake-prompt)
      [ $# -ge 2 ] || { echo "error: --wake-prompt needs TEXT" >&2; exit 2; }
      WAKE_PROMPT="$2"; shift 2 ;;
    --wake-prompt=*) WAKE_PROMPT="${1#*=}"; shift ;;
    -h|--help)
      echo "Usage: hermes-restart-gateway.sh [--dry-run] [--keep-idle-exit]"
      echo "       [--wake-session ID] [--wake-prompt TEXT]"
      exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

cur="$(gw_current_tag)"
echo "current: ${cur:-unknown}"
echo "gateway before:"
for p in $(gw_pids); do
  rel="$(gw_release "$p")"
  [ -n "$rel" ] || rel="unknown"
  flag="$(gw_idle_exit "$p")"
  [ "$flag" = yes ] && flag=" [--idle-exit]" || flag=""
  echo "  PID $p: loaded $rel$flag"
done

idle_sec="$(gw_idle_exit_seconds)"
if [ "$KEEP_IDLE" = 0 ] && [ "$idle_sec" != "0" ] && [ "$idle_sec" != "0.0" ]; then
  echo "disabling on-demand idle exit (was ${idle_sec}s): hermes config set gateway.unmanaged_idle_exit_seconds 0"
  [ "$DRY" = 1 ] || hermes config set gateway.unmanaged_idle_exit_seconds 0 >/dev/null
fi

if [ -n "$WAKE_SESSION" ]; then
  old_pids="$(gw_pids | tr '\n' ' ')"
  echo "wake session after restart: $WAKE_SESSION (log: $ROOT/logs/wake-session.log)"
  if [ "$DRY" = 1 ]; then
    echo "[dry-run] would run: hermes-wake-session.sh --session $WAKE_SESSION --old-pids \"$old_pids\""
  else
    mkdir -p "$ROOT/logs"
    if [ -n "$WAKE_PROMPT" ]; then
      setsid "$SCRIPT_DIR/hermes-wake-session.sh" --session "$WAKE_SESSION" --prompt "$WAKE_PROMPT" --old-pids "$old_pids" >>"$ROOT/logs/wake-session.log" 2>&1 < /dev/null &
    else
      setsid "$SCRIPT_DIR/hermes-wake-session.sh" --session "$WAKE_SESSION" --old-pids "$old_pids" >>"$ROOT/logs/wake-session.log" 2>&1 < /dev/null &
    fi
  fi
fi

if [ "$DRY" = 1 ]; then
  echo "[dry-run] would run: hermes gateway restart --detach -y"
  exit 0
fi

before_pids="$(gw_pids | tr '\n' ' ')"
echo "restarting via: hermes gateway restart --detach -y"
hermes gateway restart --detach -y

# The CLI returns once the replacement is detached; the old process can take
# ~15s to drain and the new one ~30s to warm up. Wait for a new PID, then for
# the webapp to answer before reporting the result.
wait_sec="${RESTART_WAIT:-120}"
deadline=$((SECONDS + wait_sec))
ready=0
while [ "$SECONDS" -lt "$deadline" ]; do
  old_alive=0
  for p in $before_pids; do
    if kill -0 "$p" 2>/dev/null; then old_alive=1; break; fi
  done
  pids="$(gw_pids)"
  if [ "$old_alive" = 0 ] && [ -n "$pids" ]; then ready=1; break; fi
  sleep 2
done
if [ "$ready" = 0 ]; then
  echo "  [WARN] new gateway not confirmed within ${wait_sec}s"
fi

web_deadline=$((SECONDS + 30))
code=000
while [ "$SECONDS" -lt "$web_deadline" ]; do
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 http://127.0.0.1:9120/ 2>/dev/null || true)"
  [ -n "$code" ] || code=000
  case "$code" in 200|302) break ;; esac
  sleep 1
done

echo "gateway after:"
pids="$(gw_pids)"
if [ -z "$pids" ]; then
  echo "  [WARN] no gateway running (start with: hermes gateway run --quiet)"
else
  for p in $pids; do
    rel="$(gw_release "$p")"
    [ -n "$rel" ] || rel="unknown"
    mark=""
    [ -n "$cur" ] && [ "$rel" = "$cur" ] && mark=" (matches current)"
    echo "  PID $p: loaded $rel$mark"
  done
fi
case "$code" in
  200|302) echo "webapp http://127.0.0.1:9120 -> $code (healthy; 302 to /login expected)" ;;
  *) echo "webapp http://127.0.0.1:9120 -> $code (check webapp.enabled or startup; not a gateway-code problem)" ;;
esac
