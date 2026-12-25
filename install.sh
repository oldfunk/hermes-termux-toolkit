#!/data/data/com.termux/files/usr/bin/bash
# install.sh — one-line bootstrap for hermes-termux-toolkit.
# Installs prerequisites (official Termux repos only), clones the toolkit,
# puts `hermes-termux` on PATH, then hands off to `hermes-termux install`.
#
#   curl -fsSL https://raw.githubusercontent.com/oldfunk/hermes-termux-toolkit/main/install.sh | bash
#   bash install.sh [TAG] [--no-switch]
#
# Safe to re-run: git clone is skipped if the toolkit dir already exists,
# and the update engine only rebuilds when a release is missing.
set -euo pipefail

REPO_URL="https://github.com/oldfunk/hermes-termux-toolkit.git"
TOOLKIT_DIR="${HERMES_TOOLKIT_DIR:-$HOME/hermes-termux-toolkit}"
TAG="${1:-}"
EXTRA="${2:-}"
case "$EXTRA" in --no-switch|"") : ;; -*) echo "unknown option: $EXTRA" >&2; exit 2 ;; esac

echo "== hermes-termux-toolkit bootstrap"
echo "   (prerequisites come from the official Termux repositories only)"

if ! command -v uv >/dev/null 2>&1 || ! command -v git >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1; then
  echo "== pkg install -y uv git curl"
  pkg install -y uv git curl
fi

if [ -d "$TOOLKIT_DIR/.git" ]; then
  echo "== toolkit present at $TOOLKIT_DIR (pulling latest)"
  git -C "$TOOLKIT_DIR" pull --ff-only || echo "   (pull skipped/failed; using local copy)"
else
  echo "== cloning $REPO_URL"
  git clone "$REPO_URL" "$TOOLKIT_DIR"
fi

chmod +x "$TOOLKIT_DIR"/bin/*.sh
ln -sf "$TOOLKIT_DIR/bin/hermes-termux.sh" "$PREFIX/bin/hermes-termux"
echo "== hermes-termux installed: $PREFIX/bin/hermes-termux"
echo "   try: hermes-termux status | hermes-termux doctor"
echo ""
echo "== starting: hermes-termux install $TAG $EXTRA"
"$PREFIX/bin/hermes-termux" install $TAG $EXTRA
echo "== bootstrap done. Next:"
echo "   hermes-termux doctor          # graded self-check"
echo "   hermes gateway run --quiet    # load the new code (stop old PID first)"
