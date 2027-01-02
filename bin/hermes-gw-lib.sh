#!/data/data/com.termux/files/usr/bin/bash
# Shared gateway-inspection helpers for hermes-termux-toolkit.
#
# Loaded release is read from HERMES_RELEASE in the process environment
# (the $PREFIX/bin/hermes wrapper exports it), then from /proc/<pid>/maps,
# NOT from argv or the `current` symlink: the wrapper execs
# `current/.venv/bin/python`, so a daemon booted before an update still
# shows `current` in its cmdline while its mmap entries keep the release
# directory it actually loaded.

ROOT="${HERMES_SRC_ROOT:-$HOME/hermes-src}"

gw_pids() {
  pgrep -f 'hermes_cli.main.*gateway [r]un' 2>/dev/null | sort -n || true
}

gw_cmdline() {
  tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null || true
}

gw_release() {
  local rel
  # The wrapper exports HERMES_RELEASE, so a gateway started through it
  # reports the release it was launched from even when the `current` symlink
  # has since moved (and even when no native extension maps the release path).
  rel="$(tr '\0' '\n' < "/proc/$1/environ" 2>/dev/null | sed -n 's/^HERMES_RELEASE=//p' | head -1 || true)"
  if [ -n "$rel" ] && [ -x "$ROOT/releases/$rel/.venv/bin/hermes" ]; then
    printf '%s' "$rel"
    return 0
  fi
  rel="$(grep -oE 'releases/v[0-9]+\.[0-9]+\.[0-9]+[^/]*' "/proc/$1/maps" 2>/dev/null \
    | head -1 | sed 's#.*releases/##' || true)"
  if [ -z "$rel" ]; then
    # Very young daemon may not have mapped any native extension yet; an
    # explicit release path in argv is still useful (the `current` wrapper
    # deliberately has no tag, so it cannot falsely report a release).
    rel="$(gw_cmdline "$1" | grep -oE 'releases/v[0-9]+\.[0-9]+\.[0-9]+[^ ]*' \
      | head -1 | sed 's#.*releases/##' || true)"
  fi
  printf '%s' "$rel"
}

gw_idle_exit() {
  case "$(gw_cmdline "$1")" in
    *--idle-exit*) echo yes ;;
    *) echo no ;;
  esac
}

# `hermes config get` prints a cosmetic "install out of sync" warning on
# stderr; read stdout only and fall back to upstream's default 600 seconds.
gw_idle_exit_seconds() {
  local v
  v="$(hermes config get gateway.unmanaged_idle_exit_seconds 2>/dev/null | tail -1 || true)"
  case "$v" in
    ''|*[!0-9.]*) echo 600 ;;
    *) echo "$v" ;;
  esac
}

gw_current_tag() {
  local link
  link="$(readlink "$ROOT/current" 2>/dev/null || true)"
  [ -n "$link" ] && basename "$link" || true
}

gw_previous_tag() {
  [ -f "$ROOT/previous" ] && cat "$ROOT/previous" 2>/dev/null || true
}

# Human-readable next-step advice after activate/update.
gw_advice() {
  local cur; cur="$(gw_current_tag)"
  local pids; pids="$(gw_pids)"
  local idle_sec; idle_sec="$(gw_idle_exit_seconds)"
  local p rel flag
  if [ -z "$pids" ]; then
    echo "   no gateway running; start with: hermes gateway run --quiet"
  else
    for p in $pids; do
      rel="$(gw_release "$p")"
      flag="$(gw_idle_exit "$p")"
      [ "$flag" = yes ] && flag=" [--idle-exit]" || flag=""
      if [ -z "$rel" ]; then
        echo "   gateway PID $p: loaded release unknown$flag"
      elif [ "$rel" = "$cur" ]; then
        echo "   gateway PID $p: loaded $rel (matches current)$flag"
      else
        echo "   gateway PID $p: loaded $rel, current is $cur — run: hermes-termux restart-gateway$flag"
      fi
    done
  fi
  case "$idle_sec" in
    0|0.0) : ;;
    *) echo "   on-demand gateways self-retire after ${idle_sec}s; to stay resident: hermes config set gateway.unmanaged_idle_exit_seconds 0" ;;
  esac
  echo "   do not kill the gateway from inside a Hermes chat session (its owner-death process_supervisor reaps tool processes); use hermes-termux restart-gateway from a plain Termux shell"
}
