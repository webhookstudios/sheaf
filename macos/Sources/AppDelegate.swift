import Cocoa
import Carbon.HIToolbox
import ServiceManagement

/// System-wide keyboard shortcuts (Carbon hot keys need no extra permission).
enum HotKeys {
    private static var handlers: [UInt32: () -> Void] = [:]
    private static var installed = false

    static func register(key: Int, modifiers: Int, _ handler: @escaping () -> Void) {
        install()
        let id = UInt32(handlers.count + 1)
        handlers[id] = handler
        var ref: EventHotKeyRef?
        RegisterEventHotKey(UInt32(key), UInt32(modifiers),
                            EventHotKeyID(signature: OSType(0x5348_4546), id: id),
                            GetApplicationEventTarget(), 0, &ref)
    }

    private static func install() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            HotKeys.fire(hk.id)
            return noErr
        }, 1, &spec, nil, nil)
    }

    fileprivate static func fire(_ id: UInt32) { handlers[id]?() }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let drag = DragTracker()
    private var started = false
    private var permissionTimer: Timer?
    private var menuFront: ManagedWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: [Prefs.holdToGroupKey: true, Prefs.hideStackedShadowsKey: true])

        // Start at login unless the user switched that off in the menu. Re-checked every launch
        // so the registration survives the app being rebuilt or moved.
        UserDefaults.standard.register(defaults: ["launchAtLogin": true])
        if UserDefaults.standard.bool(forKey: "launchAtLogin"), SMAppService.mainApp.status != .enabled {
            try? SMAppService.mainApp.register()
        }
        UserDefaults.standard.set(SMAppService.mainApp.status == .enabled, forKey: "loginItemActive")

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            let img = NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: "Sheaf")
            img?.isTemplate = true
            button.image = img
            if img == nil { button.title = "▤" }
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        if AXIsProcessTrusted() {
            startManaging()
        } else {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
                if AXIsProcessTrusted() {
                    t.invalidate()
                    self?.startManaging()
                }
            }
        }

        if !UserDefaults.standard.bool(forKey: "didShowHelp") {
            UserDefaults.standard.set(true, forKey: "didShowHelp")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.showHelp() }
        }
    }

    private func startManaging() {
        guard !started else { return }
        started = true
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.5)
        GroupManager.shared.start()
        drag.start()

        let mods = controlKey | optionKey
        HotKeys.register(key: kVK_ANSI_RightBracket, modifiers: mods) {
            if let g = GroupManager.shared.currentGroup() { GroupManager.shared.cycle(g, by: 1) }
        }
        HotKeys.register(key: kVK_ANSI_LeftBracket, modifiers: mods) {
            if let g = GroupManager.shared.currentGroup() { GroupManager.shared.cycle(g, by: -1) }
        }
        HotKeys.register(key: kVK_ANSI_G, modifiers: mods) { [weak self] in self?.groupFrontWithNext() }
        HotKeys.register(key: kVK_ANSI_A, modifiers: mods) {
            guard let app = NSWorkspace.shared.frontmostApplication else { return }
            GroupManager.shared.groupAllWindows(ofPid: app.processIdentifier)
        }
        HotKeys.register(key: kVK_ANSI_U, modifiers: mods) {
            let m = GroupManager.shared
            if let g = m.currentGroup() { m.detach(g, index: g.activeIndex) }
        }
    }

    /// ⌃⌥G: tab the front window together with the window right behind it.
    private func groupFrontWithNext() {
        guard let front = ManagedWindow.focused() else { return }
        let manager = GroupManager.shared
        let source = manager.group(containing: front.wid)
        let me = getpid()
        for info in onScreenWindows() where info.layer == 0 && info.pid != me && info.wid != front.wid {
            if source?.contains(info.wid) ?? false { continue }
            guard info.bounds.width > 120, info.bounds.height > 80,
                  let target = ManagedWindow.find(wid: info.wid, pid: info.pid) else { continue }
            manager.join(front, onto: target)
            return
        }
        NSSound.beep()
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let manager = GroupManager.shared

        guard AXIsProcessTrusted() else {
            menu.addItem(make("Grant Accessibility Access…", #selector(openAccessibilitySettings)))
            let note = NSMenuItem(title: "Sheaf needs this to move and tab windows", action: nil, keyEquivalent: "")
            note.isEnabled = false
            menu.addItem(note)
            menu.addItem(.separator())
            menu.addItem(make("How to Use Sheaf…", #selector(showHelp)))
            menu.addItem(make("Quit Sheaf", #selector(quit), key: "q"))
            return
        }

        menuFront = ManagedWindow.focused()
        let frontGroup = menuFront.flatMap { manager.group(containing: $0.wid) }

        let groupItem = NSMenuItem(title: "Group Front Window With", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        if let front = menuFront {
            for w in ManagedWindow.all() where w.wid != front.wid && !(frontGroup?.contains(w.wid) ?? false) {
                let it = make(w.menuTitle, #selector(groupFrontWith(_:)))
                it.representedObject = w
                it.image = w.icon
                sub.addItem(it)
            }
        }
        if sub.items.isEmpty {
            groupItem.isEnabled = false
        } else {
            groupItem.submenu = sub
        }
        menu.addItem(groupItem)

        let appsItem = NSMenuItem(title: "Group All Windows of App", action: nil, keyEquivalent: "")
        let appsMenu = NSMenu()
        for entry in manager.appsWithGroupableWindows() {
            let name = entry.app.localizedName ?? "App"
            let it = make("\(name) (\(entry.windows.count) windows)", #selector(groupApp(_:)))
            it.tag = Int(entry.app.processIdentifier)
            it.image = entry.windows.first?.icon
            appsMenu.addItem(it)
        }
        if appsMenu.items.isEmpty {
            appsItem.isEnabled = false
        } else {
            appsMenu.addItem(.separator())
            let hint = NSMenuItem(title: "⌃⌥A groups the front app's windows", action: nil, keyEquivalent: "")
            hint.isEnabled = false
            appsMenu.addItem(hint)
            appsItem.submenu = appsMenu
        }
        menu.addItem(appsItem)

        let ungroupCurrent = make("Ungroup Front Window's Tabs", #selector(ungroupCurrent))
        ungroupCurrent.isEnabled = frontGroup != nil
        menu.addItem(ungroupCurrent)
        let ungroupAll = make("Ungroup Everything", #selector(ungroupEverything))
        ungroupAll.isEnabled = !manager.groups.isEmpty
        menu.addItem(ungroupAll)

        menu.addItem(.separator())
        let shift = make("Hold a Window Over a Title Bar to Group", #selector(toggleShift))
        shift.state = Prefs.holdToGroup ? .on : .off
        menu.addItem(shift)
        let shadows = make("Hide Shadows of Background Tabs", #selector(toggleShadows))
        shadows.state = Prefs.hideStackedShadows ? .on : .off
        menu.addItem(shadows)
        menu.addItem(colorsMenuItem())
        let login = make("Launch at Login", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        menu.addItem(.separator())
        menu.addItem(make("How to Use Sheaf…", #selector(showHelp)))
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        menu.addItem(make("Sheaf \(version) — Website & Updates…", #selector(openWebsite)))
        menu.addItem(make("Quit Sheaf", #selector(quit), key: "q"))
    }

    @objc private func openWebsite() {
        if let url = URL(string: "https://webhookstudioapps.netlify.app/apps/sheaf") { NSWorkspace.shared.open(url) }
    }

    private func make(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: key)
        it.target = self
        return it
    }

    @objc private func groupFrontWith(_ sender: NSMenuItem) {
        guard let front = menuFront, let target = sender.representedObject as? ManagedWindow else { return }
        GroupManager.shared.join(front, onto: target)
    }

    @objc private func groupApp(_ sender: NSMenuItem) {
        GroupManager.shared.groupAllWindows(ofPid: pid_t(sender.tag))
    }

    @objc private func ungroupCurrent() {
        guard let front = menuFront, let g = GroupManager.shared.group(containing: front.wid) else { return }
        GroupManager.shared.dissolve(g, cascade: true)
    }

    @objc private func ungroupEverything() { GroupManager.shared.dissolveAll() }

    @objc private func toggleShadows() {
        Prefs.hideStackedShadows.toggle()
        GroupManager.shared.relayoutAll()
    }

    @objc private func toggleShift() { Prefs.holdToGroup.toggle() }

    // MARK: - Tab bar colours

    private func colorsMenuItem() -> NSMenuItem {
        let root = NSMenuItem(title: "Tab Bar Colors", action: nil, keyEquivalent: "")
        let menu = NSMenu()
        for part in Theme.Part.allCases {
            let current = Theme.color(part)
            let partItem = NSMenuItem(title: part.menuTitle, action: nil, keyEquivalent: "")
            partItem.image = Theme.swatch(current)
            let sub = NSMenu()

            let def = make(part.defaultTitle, #selector(pickDefaultColor(_:)))
            def.representedObject = part.rawValue
            def.image = Theme.swatch(nil)
            def.state = current == nil ? .on : .off
            sub.addItem(def)
            sub.addItem(.separator())

            for (name, color) in Theme.presets {
                let it = make(name, #selector(pickPresetColor(_:)))
                it.representedObject = [part.rawValue, name]
                it.image = Theme.swatch(color)
                if let current, current.isClose(to: color) { it.state = .on }
                sub.addItem(it)
            }
            sub.addItem(.separator())
            let custom = make("Custom Color…", #selector(pickCustomColor(_:)))
            custom.representedObject = part.rawValue
            if let current, !Theme.presets.contains(where: { current.isClose(to: $0.1) }) { custom.state = .on }
            sub.addItem(custom)

            partItem.submenu = sub
            menu.addItem(partItem)
        }
        menu.addItem(.separator())
        let reset = make("Reset All Colors", #selector(resetColors))
        reset.isEnabled = Theme.isCustomised
        menu.addItem(reset)
        let note = NSMenuItem(title: "Tip: lower Opacity in Custom Color for a see-through tint", action: nil, keyEquivalent: "")
        note.isEnabled = false
        menu.addItem(note)
        root.submenu = menu
        return root
    }

    @objc private func pickDefaultColor(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let part = Theme.Part(rawValue: raw) else { return }
        Theme.set(part, nil)
    }

    @objc private func pickPresetColor(_ sender: NSMenuItem) {
        guard let info = sender.representedObject as? [String], info.count == 2,
              let part = Theme.Part(rawValue: info[0]),
              let color = Theme.presets.first(where: { $0.0 == info[1] })?.1 else { return }
        Theme.set(part, color)
    }

    @objc private func pickCustomColor(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let part = Theme.Part(rawValue: raw) else { return }
        ThemeColorPicker.shared.pick(part)
    }

    @objc private func resetColors() { Theme.resetAll() }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                UserDefaults.standard.set(false, forKey: "launchAtLogin")
                try SMAppService.mainApp.unregister()
            } else {
                UserDefaults.standard.set(true, forKey: "launchAtLogin")
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't change Launch at Login"
            alert.informativeText = error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    @objc private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func showHelp() {
        let alert = NSAlert()
        alert.messageText = "Sheaf — tabs for any window"
        alert.informativeText = """
        Sheaf lives in the menu bar (the stacked-rectangles icon) and lets you combine windows from any apps into one tabbed window.

        MAKE A GROUP
        • Drag a window onto another window's title bar and hold it still for a moment. When the blue highlight appears, let go. (Holding ⇧ Shift skips the wait.)
        • Or drag a window onto an existing tab bar (no wait needed).
        • To tab every open window of one app together, use the menu bar icon → Group All Windows of App, or press ⌃⌥A in that app.
        • Or use the menu bar icon → Group Front Window With, the + button on a tab bar, or press ⌃⌥G to tab the front window with the one behind it.

        USE IT
        • Click a tab to switch. Scroll over the bar, or press ⌃⌥] and ⌃⌥[, to cycle.
        • Drag a tab sideways to reorder; drag it off the bar (or press ⌃⌥U) to pull it back out.
        • Hover a tab for ✕ to close that window. Right-click a tab for more.
        • Move or resize the front window and the whole group follows.

        Sheaf needs Accessibility access (System Settings → Privacy & Security → Accessibility) to move other apps' windows.
        """
        alert.addButton(withTitle: "Got It")
        if !AXIsProcessTrusted() { alert.addButton(withTitle: "Open Accessibility Settings") }
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertSecondButtonReturn { openAccessibilitySettings() }
    }

    @objc private func quit() {
        GroupManager.shared.dissolveAll()
        NSApp.terminate(nil)
    }
}
