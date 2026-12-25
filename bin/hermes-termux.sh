#!/data/data/com.termux/files/usr/bin/bash
# hermes-termux — one entry point for the Termux source toolkit.
# Mirrors the shape of the official `hermes update` idea ("one command does
# the thing") without pretending to be `hermes` itself:
#
#   hermes-termux install [TAG]     first install / repair (same as update)
#   hermes-termux update [TAG]      latest stable (or TAG), build + switch
#   hermes-termux update --no-switch  build + check only
#   hermes-termux update --fast     concurrency 2 (only with phantom
#                                   monitoring off; see update script)
#   hermes-termux rollback [TAG]    point current back (default: previous)
#   hermes-termux doctor [--fix]    graded self-check
#   hermes-termux status            current/newest/list versions at a glance
#   hermes-termux uninstall         remove the toolkit launcher (keeps code+data)
#
# Underlying scripts stay in bin/ and remain directly callable; this file
# only dispatches to them so users never need to remember path spellings.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# $0 may be the $PREFIX/bin/hermes-termux symlink; resolve it so sibling
# scripts in bin/ are found regardless of how we were invoked.
if [ -L "$0" ]; then
  SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
fi
ROOT="${HERMES_SRC_ROOT:-$HOME/hermes-src}"

latest_tag() {
  curl -fsSL "https://api.github.com/repos/${HERMES_UPSTREAM_REPO:-NousResearch/hermes-agent}/releases/latest" \
    | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -1
}

usage() {
  cat <<'EOF'
hermes-termux — Hermes Agent on Termux, from official stable source

Usage:
  hermes-termux install [TAG]        First install (same engine as update)
  hermes-termux update [TAG]         Update to latest stable (or TAG)
  hermes-termux update --no-switch   Build + self-check only, no switch
  hermes-termux update --fast        Concurrency 2 (needs phantom monitoring off)
  hermes-termux rollback [TAG]       Roll back (default: previous release)
  hermes-termux doctor [--fix]       Graded self-check (+ apply remedies)
  hermes-termux status               Show current / available / newest
  hermes-termux uninstall            Remove this launcher (downloaded source
                                     and ~/.hermes data are kept)

Examples:
  hermes-termux install
  hermes-termux update
  hermes-termux update v1.1.1 --no-switch
  hermes-termux doctor --fix
EOF
}

cmd="${1:-help}"
if [ "$#" -gt 0 ]; then shift; fi

case "$cmd" in
  install|update)
    # install and update share the same engine; install is just the name
    # users reach for on a fresh device.
    exec "$SCRIPT_DIR/hermes-termux-update.sh" "$@"
    ;;
  rollback)
    if [ "$#" -eq 0 ]; then
      # Default: the release built just before current (by mtime).
      prev=""
      best=""
      cur="$(basename "$(readlink "$ROOT/current" 2>/dev/null || echo none)")"
      for d in "$ROOT"/releases/*/; do
        [ -x "${d}.venv/bin/hermes" ] || continue
        t="$(basename "$d")"
        [ "$t" != "$cur" ] || continue
        mt="$(stat -c %Y "$d" 2>/dev/null || echo 0)"
        if [ -z "$best" ] || [ "$mt" -gt "$best" ]; then best="$mt"; prev="$t"; fi
      done
      [ -n "$prev" ] || { echo "error: no other built release to roll back to" >&2; exit 1; }
      set -- "$prev"
    fi
    exec "$SCRIPT_DIR/hermes-rollback.sh" "$@"
    ;;
  doctor)
    exec "$SCRIPT_DIR/hermes-doctor.sh" "$@"
    ;;
  status)
    echo "hermes-termux status"
    if [ -L "$ROOT/current" ]; then
      echo "  current: $(basename "$(readlink "$ROOT/current")")  ($ROOT/current -> $(readlink "$ROOT/current"))"
    else
      echo "  current: (none — run: hermes-termux install)"
    fi
    cur_name="none"
    if [ -L "$ROOT/current" ]; then cur_name="$(basename "$(readlink "$ROOT/current")")"; fi
    echo "  built releases:"
    found=0
    for d in "$ROOT"/releases/*/; do
      [ -x "${d}.venv/bin/hermes" ] || continue
      found=1
      mark=" "
      [ "$(basename "$d")" = "$cur_name" ] && mark="*"
      echo "   $mark $(basename "$d")"
    done
    [ "$found" = 1 ] || echo "    (none built yet)"
    echo "  gateway: $(pgrep -f 'hermes_cli.main.*gateway [r]un' 2>/dev/null | head -1 || echo 'not running (different check: hermes-termux doctor)')"
    newest="$(latest_tag 2>/dev/null || true)"
    [ -n "$newest" ] && echo "  newest stable upstream: $newest" || echo "  newest stable upstream: (lookup failed — offline?)"
    ;;
  uninstall)
    rm -f "$PREFIX/bin/hermes-termux"
    echo "removed $PREFIX/bin/hermes-termux (launcher only)."
    echo "Kept: $ROOT (source builds) and ~/.hermes (user data). Remove manually if unwanted."
    ;;
  help|-h|--help|"")
    usage
    ;;
  *)
    echo "unknown command: $cmd" >&2
    usage >&2
    exit 2
    ;;
esac
