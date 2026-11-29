// The tab bar's colors: the ones someone picked in Settings, or else the theme's.
// Used by the shell (extension.js) and by the settings window (prefs.js), so both
// show the same colors. No GTK here.
import {palette} from './sedge/themes.js';

export const COLOR_KEYS = ['bar-color', 'active-tab-color', 'text-color'];

// Which theme color each tab bar color follows when nobody picked one. The
// selected tab takes the theme's accent tint, so a custom accent shows there.
function themeColors(pal) {
    return {
        'bar-color': pal.window_bg,
        'active-tab-color': pal.badge_bg,
        'text-color': pal.window_fg,
    };
}

/** Whether someone picked this color in Settings. Reset clears it again. */
export function isOwnColor(settings, key) {
    return settings.get_user_value(key) !== null;
}

/** The three colors by settings key: picked ones as they are, the rest from the
 *  theme in `store` (a GSettingsStore). `dark` is whether the desktop is dark. */
export function barColors(settings, store, dark) {
    const theme = themeColors(palette(store.state(), dark)[0]);
    return Object.fromEntries(COLOR_KEYS.map(key =>
        [key, isOwnColor(settings, key) ? settings.get_string(key) : theme[key]]));
}
