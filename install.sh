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
case "$EXTRA" in --no-switch|--fast|"") : ;; -*) echo "unknown option: $EXTRA" >&2; exit 2 ;; esac

echo "== hermes-termux-toolkit bootstrap"
echo "   (prerequisites come from the official Termux repositories only)"
echo "   Note: building Hermes on a phone is slow — a cold serial build can"
echo "   take tens of minutes (old devices: longer). That is expected; the"
echo "   progress line/bar shows the crate currently compiling."

# Full build prerequisites (verified on a near-fresh Termux):
#   uv/git/curl  — toolkit + clone + download
#   clang/rust/build-essential/pkg-config — C/Rust extension builds
#     (cffi needs aarch64-linux-android-clang; maturin crates need cargo)
#   libjpeg-turbo/libtiff/libwebp/libheif — Pillow / pillow-heif headers
# Missing any of these fails mid-build with a confusing package error.
missing=""
for t in uv git curl clang rustc pkg-config; do
  command -v "$t" >/dev/null 2>&1 || missing="$missing $t"
done
for h in "$PREFIX/include/jpeglib.h" "$PREFIX/include/tiff.h" "$PREFIX/include/webp/decode.h"; do
  [ -f "$h" ] || missing="$missing headers:$(basename "$(dirname "$h")")"
done
pkg-config --exists libheif 2>/dev/null || missing="$missing libheif"
if [ -n "$missing" ]; then
  echo "== pkg install -y uv git curl clang rust build-essential pkg-config libjpeg-turbo libtiff libwebp libheif"
  echo "   (missing:$missing)"
  pkg install -y uv git curl clang rust build-essential pkg-config libjpeg-turbo libtiff libwebp libheif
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
SKILL_SRC="$TOOLKIT_DIR/skill/hermes-termux-update/SKILL.md"
SKILL_DST="$HOME/.hermes/skills/hermes-termux-update/SKILL.md"
if [ -f "$SKILL_SRC" ]; then
  mkdir -p "$(dirname "$SKILL_DST")"
  cp "$SKILL_SRC" "$SKILL_DST"
  echo "== skill installed: $SKILL_DST"
fi
echo "== hermes-termux installed: $PREFIX/bin/hermes-termux"
echo "   try: hermes-termux status | hermes-termux doctor"
echo ""
echo "== starting: hermes-termux install $TAG $EXTRA"
"$PREFIX/bin/hermes-termux" install $TAG $EXTRA
echo "== bootstrap done. Next:"
echo "   hermes-termux doctor          # graded self-check"
echo "   hermes-termux restart-gateway # load the new code (version-aware, official CLI)"
echo "   hermes-termux update          # later: update + auto-restart + wake this chat"
