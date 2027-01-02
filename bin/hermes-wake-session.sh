#!/data/data/com.termux/files/usr/bin/bash
# hermes-wake-session — resume a gateway session after a gateway restart.
#
# Why this works: `hermes chat --resume <id> -Q -q <prompt>` is gateway-backed
# (hermes_cli/gateway_agent.py): the CLI submits `prompt.submit` to the running
# gateway and the turn executes in that session, not in a local CLI agent. Any
# Desktop/Web client attached to the session sees the new turn and the reply.
#
# The update engine starts this helper *before* `hermes gateway restart` with
# `--old-pids <current gateway pids>`. This script is spawned with setsid, so
# it survives the old gateway's owner-death process supervisor. It waits until
# those old PIDs are gone and a new gateway is healthy, then submits a
# continuation prompt to the same session.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=hermes-gw-lib.sh
source "$SCRIPT_DIR/hermes-gw-lib.sh"

SESSION="${HERMES_SESSION_ID:-}"
PROMPT=""
OLD_PIDS=""
TIMEOUT=180
DRY=0

usage() {
  cat <<'EOF'
hermes-wake-session.sh [--session ID] [--prompt TEXT] [--old-pids "p1 p2"]
                       [--timeout SECONDS] [--dry-run]

Resume an existing gateway session with a continuation turn. Defaults:
  --session  $HERMES_SESSION_ID (required when that is unset)
  --prompt   "【自动续跑】网关已重启到 <current>；..."
  --timeout  180 seconds waiting for the gateway to become healthy
  --old-pids gateway PIDs that must exit first (used before a restart)
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --session)
      [ $# -ge 2 ] || { echo "error: --session needs an ID" >&2; exit 2; }
      SESSION="$2"; shift 2 ;;
    --session=*) SESSION="${1#*=}"; shift ;;
    --prompt)
      [ $# -ge 2 ] || { echo "error: --prompt needs TEXT" >&2; exit 2; }
      PROMPT="$2"; shift 2 ;;
    --prompt=*) PROMPT="${1#*=}"; shift ;;
    --old-pids)
      [ $# -ge 2 ] || { echo "error: --old-pids needs a quoted PID list" >&2; exit 2; }
      OLD_PIDS="$2"; shift 2 ;;
    --old-pids=*) OLD_PIDS="${1#*=}"; shift ;;
    --timeout)
      [ $# -ge 2 ] || { echo "error: --timeout needs SECONDS" >&2; exit 2; }
      TIMEOUT="$2"; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

case "$TIMEOUT" in
  ''|*[!0-9]*) echo "error: --timeout must be a whole number of seconds" >&2; exit 2 ;;
esac

[ -n "$SESSION" ] || {
  echo "error: no session id (pass --session or set HERMES_SESSION_ID)" >&2
  exit 2
}

if [ -z "$PROMPT" ]; then
  tag="$(gw_current_tag 2>/dev/null || true)"
  [ -n "$tag" ] || tag="新版本"
  PROMPT="【自动续跑】网关已重启到 ${tag}；请先运行 hermes-termux status 和 hermes-termux doctor 确认，然后继续之前被中断的任务并向用户汇报。不要再次重启网关。"
fi

log() { printf '[%s] %s\n' "$(date '+%F %T')" "$*"; }

log "wake helper start: session=$SESSION old_pids=${OLD_PIDS:-none} timeout=${TIMEOUT}s"

if [ "$DRY" = 1 ]; then
  echo "[dry-run] would wait until old gateway PIDs are gone and a new gateway is healthy,"
  echo "           discard any unknown admission on $SESSION, then run:"
  echo "  hermes chat --resume \"$SESSION\" -Q -q \"$PROMPT\""
  exit 0
fi

wait_gateway() {
  local deadline=$((SECONDS + TIMEOUT))
  local old_alive p pids code web_deadline last_log rels r
  last_log=$SECONDS
  while [ "$SECONDS" -lt "$deadline" ]; do
    old_alive=0
    for p in $OLD_PIDS; do
      if kill -0 "$p" 2>/dev/null; then old_alive=1; break; fi
    done
    pids="$(gw_pids)"
    if [ "$old_alive" = 0 ] && [ -n "$pids" ]; then
      # A fresh process can take a few seconds to bind its webapp; the CLI
      # itself waits for the control socket, so a silent 9120 is only a warning.
      web_deadline=$((SECONDS + 30))
      rels=""
      for p in $pids; do
        r="$(gw_release "$p")"
        rels="${rels}${rels:+ }$p:${r:-unknown}"
      done
      while [ "$SECONDS" -lt "$web_deadline" ]; do
        code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 http://127.0.0.1:9120/ 2>/dev/null || true)"
        [ -n "$code" ] || code=000
        case "$code" in
          200|302) log "gateway ready: releases=$rels webapp=$code"; return 0 ;;
        esac
        sleep 1
      done
      log "gateway up: releases=$rels webapp 9120 not healthy (continuing; CLI will attach)"
      return 0
    fi
    if [ $((SECONDS - last_log)) -ge 10 ]; then
      log "waiting: old_alive=$old_alive gateway_pids=$(echo "$pids" | tr '\n' ' ')"
      last_log=$SECONDS
    fi
    sleep 2
  done
  log "ERROR: gateway not ready within ${TIMEOUT}s (old_pids=${OLD_PIDS:-none})" >&2
  return 1
}

wait_gateway || exit 1

# A crash (not a planned restart) can fence an unknown admission and make
# `hermes chat --resume` exit 3; acknowledge it first. On a planned restart
# this is a harmless no-op. The lost input is not replayed.
hermes sessions discard "$SESSION" -y 2>&1 || true

log "submitting continuation prompt to session $SESSION"
if hermes chat --resume "$SESSION" -Q -q "$PROMPT"; then
  rc=0
else
  rc=$?
fi
log "wake helper done rc=$rc"
exit "$rc"
