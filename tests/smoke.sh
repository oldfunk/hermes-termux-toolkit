#!/data/data/com.termux/files/usr/bin/bash
# Smoke checks for hermes-termux-toolkit scripts (no network, no install).
set -euo pipefail
cd "$(dirname "$0")/.."
for f in bin/*.sh; do bash -n "$f"; echo "syntax-ok: $f"; done
# Pitfall-1 regression: version capture must not die under pipefail.
bash -c 'set -euo pipefail; out=$(mktemp); python3 -c "print(\"a\"); print(\"b\"); print(\"c\")" > "$out" 2>&1; head -2 "$out" >/dev/null; echo "pipefail-capture-ok"'
# Pitfall-3 regression: tar|head pattern must NOT appear in update script.
if grep -q 'tar -tzf.*| head' bin/hermes-termux-update.sh; then
  echo "FAIL: tar|head SIGPIPE pattern still present" >&2; exit 1
fi
echo "smoke: PASS"
