#!/data/data/com.termux/files/usr/bin/bash
# Smoke checks for hermes-termux-toolkit scripts (no network, no install,
# no gateway restarts).
set -euo pipefail
cd "$(dirname "$0")/.."
for f in bin/*.sh; do bash -n "$f"; echo "syntax-ok: $f"; done
# Pitfall-1 regression: version capture must not die under pipefail.
bash -c 'set -euo pipefail; out=$(mktemp); python3 -c "print(\"a\"); print(\"b\"); print(\"c\")" > "$out" 2>&1; head -2 "$out" >/dev/null; echo "pipefail-capture-ok"'
# Pitfall-3 regression: tar|head pattern must NOT appear in update script.
if grep -q 'tar -tzf.*| head' bin/hermes-termux-update.sh; then
  echo "FAIL: tar|head SIGPIPE pattern still present" >&2; exit 1
fi
# P0 regression: no legacy "kill the old PID" guidance in scripts or skill.
if grep -rniE 'stop (the )?old PID|kill the old gateway PID' bin/ skill/ install.sh README.md; then
  echo "FAIL: legacy manual-kill gateway guidance still present" >&2; exit 1
fi
# P0: gateway inspection helpers must report a loaded release from /proc/maps
# (not just argv) and a numeric idle-exit setting.
# shellcheck source=../bin/hermes-gw-lib.sh
source bin/hermes-gw-lib.sh
case "$(gw_idle_exit_seconds)" in
  ''|*[!0-9.]*) echo "FAIL: gw_idle_exit_seconds not numeric" >&2; exit 1 ;;
esac
echo "gw-idle-exit-seconds-ok: $(gw_idle_exit_seconds)"
pids="$(gw_pids)"
if [ -n "$pids" ]; then
  for p in $pids; do
    rel="$(gw_release "$p")"
    echo "gw-release-ok: PID $p -> ${rel:-unknown}"
  done
fi
help_out="$(bash bin/hermes-termux.sh --help)"
grep -q 'restart-gateway' <<<"$help_out"
grep -q -- '--no-restart-gateway' <<<"$help_out"
grep -q 'wake-session' <<<"$help_out"
bash bin/hermes-termux.sh wake-session --dry-run --session local-smoke-test >/dev/null
plan="$(HERMES_SESSION_ID=local-smoke bash bin/hermes-termux-update.sh --dry-run)"
grep -q 'restart-gateway: 1' <<<"$plan"
grep -q 'wake-session: 1 (local-smoke)' <<<"$plan"
plan="$(HERMES_SESSION_ID=local-smoke bash bin/hermes-termux-update.sh --no-restart-gateway --dry-run)"
grep -q 'restart-gateway: 0' <<<"$plan"
grep -q 'wake-session: 0' <<<"$plan"
plan="$(HERMES_SESSION_ID=local-smoke bash bin/hermes-termux-update.sh --no-wake-session --dry-run)"
grep -q 'restart-gateway: 1' <<<"$plan"
grep -q 'wake-session: 0' <<<"$plan"
for bad in "--no-switch --restart-gateway" "--no-switch --wake-session" "--no-restart-gateway --wake-session"; do
  if bash bin/hermes-termux-update.sh $bad >/dev/null 2>&1; then
    echo "FAIL: update $bad should be rejected" >&2
    exit 1
  fi
done
wake_plan="$(bash bin/hermes-restart-gateway.sh --dry-run --wake-session local-smoke-test)"
grep -q 'hermes-wake-session.sh' <<<"$wake_plan"
bash bin/hermes-termux.sh restart-gateway --dry-run
echo "smoke: PASS"
