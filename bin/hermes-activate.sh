#!/data/data/com.termux/files/usr/bin/bash
# hermes-activate — point ~/hermes-src/current and the $PREFIX/bin launchers
# at a built release. The `hermes` wrapper uses `python -m hermes_cli.main`
# so the process cmdline keeps the argv shape Termux autostart helpers
# (~/.bashrc, .termux/boot/*.sh) pgrep for.
set -euo pipefail

ROOT="${HERMES_SRC_ROOT:-$HOME/hermes-src}"
PREFIX_BIN="${PREFIX:-/data/data/com.termux/files/usr}/bin"
VERSION="${1:-}"
if [ -z "$VERSION" ]; then
  [ -L "$ROOT/current" ] || { echo "usage: hermes-activate.sh <version>" >&2; exit 2; }
  VERSION="$(basename "$(readlink "$ROOT/current")")"
fi
REL="$ROOT/releases/$VERSION"
[ -x "$REL/.venv/bin/python" ] || { echo "no built venv in $REL" >&2; exit 1; }
[ -x "$REL/.venv/bin/hermes" ] || { echo "no hermes entrypoint in $REL/.venv/bin" >&2; exit 1; }

mkdir -p "$ROOT/releases"
# Record the previous release explicitly (rollback no longer has to guess by
# mtime, which can pick the wrong release after repeated updates).
prev=""
if [ -L "$ROOT/current" ]; then
  prev="$(basename "$(readlink "$ROOT/current")")"
fi
ln -sfn "$REL" "$ROOT/current"
if [ -n "$prev" ] && [ "$prev" != "$VERSION" ]; then
  printf '%s\n' "$prev" > "$ROOT/previous"
fi
cat > "$PREFIX_BIN/hermes" <<EOF
#!/data/data/com.termux/files/usr/bin/sh
export HERMES_RELEASE="$VERSION"
exec "$ROOT/current/.venv/bin/python" -m hermes_cli.main "\$@"
EOF
chmod +x "$PREFIX_BIN/hermes"
for name in hermes-agent hermes-acp; do
  if [ -x "$ROOT/current/.venv/bin/$name" ]; then
    ln -sf "$ROOT/current/.venv/bin/$name" "$PREFIX_BIN/$name"
  fi
done
echo "activated $VERSION"
echo "  current -> $REL"
echo "  previous -> $(cat "$ROOT/previous" 2>/dev/null || echo none)"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=hermes-gw-lib.sh
source "$SCRIPT_DIR/hermes-gw-lib.sh"
gw_advice
