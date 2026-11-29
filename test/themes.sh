#!/bin/bash
# Checks that the tab bar follows the theme picked in Settings, and that colors
# someone picked themselves stay in charge.
#
#   test/themes.sh            run the checks
#   SHOTS=1 test/themes.sh    also save screenshots of the bar and of Settings per theme
#
# Runs the extension from this folder in a headless nested GNOME Shell with a
# throwaway HOME, groups two windows, then changes the theme, light or dark,
# the accent and the tab bar colors, and reads the colors the bar really shows.
#
# Needs: gnome-shell, dbus-run-session, glib-compile-schemas, gdbus, gjs.
set -u

UUID=sheaf@webhookstudios.github.io
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${WORK:-$(mktemp -d)}"
glib-compile-schemas "$ROOT/$UUID/schemas"

export HOME="$WORK/home"
export GSETTINGS_BACKEND=keyfile
export GSETTINGS_SCHEMA_DIR="$ROOT/$UUID/schemas"
export XDG_CONFIG_HOME="$HOME/.config" XDG_DATA_HOME="$HOME/.local/share" XDG_CACHE_HOME="$HOME/.cache"
unset DISPLAY WAYLAND_DISPLAY
# A private runtime dir keeps the nested shell away from the real session.
# (It has to be a short path: the Wayland socket name has a length limit.)
XDG_RUNTIME_DIR="$(mktemp -d /tmp/shrun.XXXXXX)"
export XDG_RUNTIME_DIR
trap 'fusermount3 -uz "$XDG_RUNTIME_DIR/doc" 2>/dev/null; rm -rf "$XDG_RUNTIME_DIR" 2>/dev/null || true' EXIT
mkdir -p "$XDG_CONFIG_HOME/glib-2.0/settings" "$XDG_DATA_HOME/gnome-shell/extensions" "$XDG_CACHE_HOME"
ln -sfn "$ROOT/$UUID" "$XDG_DATA_HOME/gnome-shell/extensions/$UUID"

cat > "$XDG_CONFIG_HOME/glib-2.0/settings/keyfile" <<EOF
[org/gnome/shell]
enabled-extensions=['$UUID']
welcome-dialog-last-shown-version='999'
EOF

LOG="$WORK/shell.log"
echo "work dir: $WORK"
export LOG WORK UUID ROOT
export SHOTS="${SHOTS:-}"
dbus-run-session -- bash "$ROOT/test/themes-inner.sh"
