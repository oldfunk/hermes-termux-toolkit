#!/data/data/com.termux/files/usr/bin/bash
# hermes-rollback — point `current` back at a previous built release.
# Code-only rollback: config/DB migrations are one-way. If the newer release
# migrated ~/.hermes (state.db schema etc.), restore the pre-upgrade backup
# (~/hermes-backups/) as well — this script prints that reminder and does
# not touch user data.
set -euo pipefail

ROOT="${HERMES_SRC_ROOT:-$HOME/hermes-src}"
TARGET="${1:-}"
if [ -z "$TARGET" ]; then
  echo "usage: hermes-rollback.sh <tag>   (built releases:)" >&2
  for d in "$ROOT"/releases/*/; do
    [ -x "${d}.venv/bin/hermes" ] && echo "  $(basename "$d")" >&2
  done
  exit 2
fi
REL="$ROOT/releases/$TARGET"
[ -x "$REL/.venv/bin/hermes" ] || { echo "error: no built release $TARGET at $REL" >&2; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
"$SCRIPT_DIR/hermes-activate.sh" "$TARGET"
prev="$(cat "${HERMES_SRC_ROOT:-$HOME/hermes-src}/previous" 2>/dev/null || true)"
[ -z "$prev" ] || echo "previous pointer now: $prev (hermes-termux rollback)"
echo "reminder: DB migrations are one-way. If the rolled-back-from release"
echo "migrated ~/.hermes, restore ~/hermes-backups/hermes-home-pre-*.tar.gz"
echo "before restarting the gateway on the old code."
