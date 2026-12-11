# Sheaf for Mac

The Mac version of Sheaf: a menu bar app that puts windows from any apps into one tabbed group.
It is built separately from the GNOME extension and ships as `Sheaf-<version>-macos-universal.dmg`
on each GitHub release, for Apple Silicon and Intel Macs running macOS 13 or newer.

## Using it

- **Group windows:** drag a window onto another window's title bar and hold it still for a moment,
  then let go when the highlight turns solid. Holding Shift skips the wait. Dropping onto an existing
  tab bar needs no wait.
- **From a list:** click **+** on a tab bar to add one window, or every window of an app.
  The menu bar icon also has Group Front Window With and Group All Windows of App.
- **Switch tabs:** click a tab, scroll over the bar, or press ⌃⌥] and ⌃⌥[.
- **Pull a tab out:** drag it off the bar, or press ⌃⌥U. Drag a tab sideways to reorder.
- **Colors:** menu bar icon → Tab Bar Colors, for the bar, the active tab and background tabs.

Sheaf needs Accessibility access (System Settings → Privacy & Security → Accessibility) to move and
resize other apps' windows. It asks the first time it opens.

## Building

Needs Apple's Command Line Tools (`xcode-select --install`).

```bash
./build.sh            # dist/Sheaf.app and dist/Sheaf-<version>-macos-universal.dmg
./build.sh --install  # also installs to /Applications and opens it
```

Set `VERSION` in `build.sh` to the release the DMG will be attached to; the website links to
`Sheaf-<version>-macos-universal.dmg` on the matching release.

The build signs Sheaf with a certificate named "webhookstudios Sheaf Signing" from the login
keychain when it is there. Keeping the same certificate keeps Sheaf's identity stable, so macOS
remembers its Accessibility permission across updates. Without it the build signs ad hoc and every
new build has to be granted Accessibility again.
