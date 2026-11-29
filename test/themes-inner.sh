#!/bin/bash
# Second half of themes.sh, run inside the private D-Bus session.
set -u
FAILS=0
SCHEMA=org.gnome.shell.extensions.sheaf

eval_js() {
    timeout 15 gdbus call --session --dest org.gnome.Shell --object-path /org/gnome/Shell \
        --method org.gnome.Shell.Eval "$1" 2>&1
}

# Unwraps the string an Eval returned.
result() {
    sed -n "s/^(true, '\"\(.*\)\"')$/\1/p"
}

set_key() {
    gsettings set "$SCHEMA" "$1" "$2"
    sleep 1
}

desktop() {
    gsettings set org.gnome.desktop.interface color-scheme "$1"
    sleep 1
}

# The colors the theme gives, worked out by the shared kit itself:
# "bar active-tab text" for the current settings and light or dark.
expected() {
    # gjs runs a module from a file only, not from standard input.
    cat > "$WORK/expected.js" <<EOF
import Gio from 'gi://Gio';
import {palette} from 'file://$ROOT/$UUID/sedge/themes.js';
const s = new Gio.Settings({schema_id: '$SCHEMA'});
const d = new Gio.Settings({schema_id: 'org.gnome.desktop.interface'});
const state = {theme: s.get_string('theme'), scheme: s.get_string('scheme'), accent: s.get_string('accent')};
const [pal] = palette(state, d.get_string('color-scheme') === 'prefer-dark');
print([pal.window_bg, pal.badge_bg, pal.window_fg].join(' '));
EOF
    gjs -m "$WORK/expected.js"
}

# "bar active-tab text" as the shell draws them right now.
shown() {
    eval_js "(() => {
        const ext = Main.extensionManager.lookup('$UUID');
        const group = [...ext.stateObj._groups].find(g => g.windows.length > 1);
        if (!group)
            return 'no-group';
        const hex = c => '#' + [c.red, c.green, c.blue].map(v => v.toString(16).padStart(2, '0')).join('');
        const tab = [...group._bar._tabs.values()].find(t => t.style);
        return [
            hex(group._backdrop.get_theme_node().get_background_color()),
            tab ? hex(tab.get_theme_node().get_background_color()) : 'none',
            hex(group._bar.get_theme_node().get_foreground_color()),
        ].join(' ');
    })()" | result
}

check() {
    local label=$1 want=$2 got
    got=$(shown)
    if [ "$got" = "$want" ]; then
        echo "PASS  $label: $got"
    else
        echo "FAIL  $label: wanted '$want', got '$got'"
        FAILS=$((FAILS + 1))
    fi
}

# Saves a screenshot of the whole screen to $WORK/shots/<name>.png.
shot() {
    [ -n "$SHOTS" ] || return 0
    mkdir -p "$WORK/shots"
    eval_js "(() => {
        const Gio = imports.gi.Gio;
        const Shell = imports.gi.Shell;
        const stream = Gio.File.new_for_path('$WORK/shots/$1.png').replace(null, false, 0, null);
        new Shell.Screenshot().screenshot(false, stream, (s, res) => {
            s.screenshot_finish(res);
            stream.close(null);
        });
        return 'ok';
    })()" > /dev/null
    sleep 1.5
}

gnome-shell --headless --wayland --no-x11 --unsafe-mode --virtual-monitor 1280x800 \
    > "$LOG" 2>&1 &
SHELL_PID=$!
for _ in $(seq 1 60); do
    eval_js 'Main.layoutManager._startingUp' | grep -q "'false'" && break
    sleep 0.5
done
sleep 2

for title in 'Sheaf test A' 'Sheaf test B'; do
    WAYLAND_DISPLAY=wayland-0 GDK_BACKEND=wayland gjs -m "$ROOT/test/window.js" "$title" >> "$LOG" 2>&1 &
    sleep 1.5
done
sleep 1
eval_js "(() => {
    const sheaf = Main.extensionManager.lookup('$UUID').stateObj;
    const [a, b] = global.display.list_all_windows()
        .filter(w => w.title?.startsWith('Sheaf test'))
        .sort((x, y) => x.title.localeCompare(y.title));
    a.move_resize_frame(false, 160, 120, 900, 520);
    sheaf._join([b], a, b);
    return 'grouped';
})()" > /dev/null
sleep 2

if [ -n "$SHOTS" ]; then
    WAYLAND_DISPLAY=wayland-0 gnome-extensions prefs "$UUID" >> "$LOG" 2>&1 &
    sleep 6
    eval_js "(() => {
        const w = global.display.list_all_windows().find(w => w.title === 'Sheaf');
        w?.move_resize_frame(false, 600, 20, 640, 760);
        return 'ok';
    })()" > /dev/null
    sleep 1.5
fi

desktop default
check "Sedge, light desktop (the default)" "$(expected)"
[ "$(shown | cut -d' ' -f1)" = '#eef2ec' ] || { echo "FAIL  Sedge light bar is not #eef2ec"; FAILS=$((FAILS + 1)); }
shot sedge-light

desktop prefer-dark
check "Sedge, dark desktop" "$(expected)"
[ "$(shown | cut -d' ' -f1)" = '#18201c' ] || { echo "FAIL  Sedge dark bar is not #18201c"; FAILS=$((FAILS + 1)); }
shot sedge-dark

set_key scheme light
check "Sedge set to Light on a dark desktop" "$(expected)"
set_key scheme system

set_key theme ember
check "Ember (always dark)" "$(expected)"
[ "$(shown | cut -d' ' -f1)" = '#1c1714' ] || { echo "FAIL  Ember bar is not #1c1714"; FAILS=$((FAILS + 1)); }
shot ember

set_key theme sky
check "Sky (always light), on a dark desktop" "$(expected)"
[ "$(shown | cut -d' ' -f1)" = '#eef3f8' ] || { echo "FAIL  Sky bar is not #eef3f8"; FAILS=$((FAILS + 1)); }
shot sky

set_key theme sedge
set_key accent "'#c0392b'"
check "Sedge with a custom accent (selected tab)" "$(expected)"
shot accent

# Colors picked in Settings stay in charge; Reset goes back to the theme.
set_key bar-color "'#7a2f5c'"
set_key theme ember
WANT="#7a2f5c $(expected | cut -d' ' -f2-)"
check "own bar color stays when the theme changes" "$WANT"
shot own-color
gsettings reset "$SCHEMA" bar-color
sleep 1
check "after Reset the bar follows the theme again" "$(expected)"

kill "$SHELL_PID" 2>/dev/null
wait "$SHELL_PID" 2>/dev/null

ERRORS=$(grep -c -E 'JS ERROR|sheaf.*(Error|error)' "$LOG")
echo "JS errors in the shell log: $ERRORS"
[ "$ERRORS" -eq 0 ] || grep -E 'JS ERROR|sheaf.*(Error|error)' "$LOG" | head -20
[ "$FAILS" -eq 0 ] && [ "$ERRORS" -eq 0 ] && echo "ALL PASSED" || { echo "$FAILS check(s) failed"; exit 1; }
