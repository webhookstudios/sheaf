import Cocoa
import ApplicationServices

let tabBarHeight: CGFloat = 30

enum Prefs {
    static let holdToGroupKey = "holdOverTitleBarToGroup"
    /// Hovering a dragged window over another window's title bar for a moment arms the drop.
    static var holdToGroup: Bool {
        get { UserDefaults.standard.bool(forKey: holdToGroupKey) }
        set { UserDefaults.standard.set(newValue, forKey: holdToGroupKey) }
    }
    static let holdDelay: TimeInterval = 0.5

    static let hideStackedShadowsKey = "hideStackedShadows"
    /// Background tabs sit slightly inside the front window so their shadows don't pile up under it.
    static var hideStackedShadows: Bool {
        get { UserDefaults.standard.bool(forKey: hideStackedShadowsKey) }
        set { UserDefaults.standard.set(newValue, forKey: hideStackedShadowsKey) }
    }
}

/// Where a background tab sits for a group whose front window is at `f`.
/// macOS gives every window its own shadow, so windows stacked at the exact same frame add up to a
/// heavy dark halo. Tucking the hidden ones inside the front window's edges keeps their shadows
/// covered, leaving just the front window's normal shadow.
func backgroundFrame(for f: CGRect) -> CGRect {
    guard Prefs.hideStackedShadows else { return f }
    let side: CGFloat = 32, bottom: CGFloat = 56
    guard f.width > side * 2 + 200, f.height > bottom + 150 else { return f }
    return CGRect(x: f.minX + side, y: f.minY, width: f.width - side * 2, height: f.height - bottom)
}

/// A set of windows shown as tabs. All members share one frame; the active one is in front.
final class TabGroup {
    var windows: [ManagedWindow]
    var activeIndex = 0
    var frame: CGRect                 // AX coords of the active window
    var needsConform = true           // other members still have to be moved to `frame`
    var ignoreStackingUntil = Date.distantPast
    let bar = TabBarPanel()
    /// Bumped on every resize so background work for an older size gives up.
    let sync = SyncGeneration()

    init(windows: [ManagedWindow], frame: CGRect) {
        self.windows = windows
        self.frame = frame
        bar.tabView.group = self
    }

    var active: ManagedWindow { windows[activeIndex] }
    func contains(_ wid: CGWindowID) -> Bool { windows.contains { $0.wid == wid } }
    func index(of wid: CGWindowID) -> Int? { windows.firstIndex { $0.wid == wid } }

    var barFrameAX: CGRect {
        CGRect(x: frame.minX, y: frame.minY - tabBarHeight, width: frame.width, height: tabBarHeight)
    }
}

/// Thread-safe counter shared between the main thread and background resize work.
final class SyncGeneration {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
    func isCurrent(_ v: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return value == v }
}

/// Live-follow state for one background tab: only the newest target frame matters, so a slow app
/// skips the in-between sizes instead of working through a backlog.
final class Follower {
    let lock = NSLock()
    var target: CGRect?
    var running = false
}

final class GroupManager {
    static let shared = GroupManager()
    private var followers: [CGWindowID: Follower] = [:]
    /// Other apps can be slow to answer, so window resizes run here, all windows at once,
    /// instead of one after another on the main thread.
    private let axQueue = DispatchQueue(label: "sheaf.resize", qos: .userInteractive, attributes: .concurrent)
    private(set) var groups: [TabGroup] = []
    private var timer: Timer?
    private var tickCount = 0

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.tick() }
    }

    func group(containing wid: CGWindowID) -> TabGroup? {
        groups.first { $0.contains(wid) }
    }

    /// Windows that are not in any group yet.
    func ungroupedWindows() -> [ManagedWindow] {
        ManagedWindow.all().filter { group(containing: $0.wid) == nil }
    }

    /// The group the user is working in right now, if any.
    func currentGroup() -> TabGroup? {
        guard let w = ManagedWindow.focused() else { return nil }
        return group(containing: w.wid)
    }

    // MARK: - Sync loop

    /// Keeps tab bars glued to their windows and group state in step with reality.
    func tick() {
        guard !groups.isEmpty else { return }
        tickCount += 1

        // Drop windows that were closed, and groups that are no longer groups.
        // (Checked a few times a second rather than every tick: asking each app is slow.)
        for g in groups where tickCount % 4 == 0 {
            let activeWid = g.active.wid
            let before = g.windows.count
            g.windows.removeAll { w in
                guard let reason = w.closedReason() else { return false }
                NSLog("Sheaf: removing \(w.appName) window \(w.wid) from group (\(reason))")
                return true
            }
            guard g.windows.count != before else { continue }
            g.activeIndex = g.index(of: activeWid) ?? min(g.activeIndex, max(0, g.windows.count - 1))
            g.bar.tabView.needsDisplay = true
        }
        for g in groups where g.windows.count < 2 { dissolve(g, cascade: false) }
        if tickCount % 20 == 0 {
            let live = Set(groups.flatMap { $0.windows.map(\.wid) })
            followers = followers.filter { live.contains($0.key) }
        }

        let screen = onScreenWindows()
        var z: [CGWindowID: Int] = [:]
        for (i, w) in screen.enumerated() where z[w.wid] == nil { z[w.wid] = i }
        let mouseDown = NSEvent.pressedMouseButtons & 1 != 0
        let refreshTitles = tickCount % 5 == 0

        for g in groups {
            // Whichever member is frontmost on screen is the active tab (covers ⌘-Tab, Dock clicks, etc.).
            if Date() > g.ignoreStackingUntil {
                var best: (z: Int, index: Int)?
                for (i, w) in g.windows.enumerated() {
                    if let zi = z[w.wid], zi < (best?.z ?? Int.max) { best = (zi, i) }
                }
                if let best, best.index != g.activeIndex {
                    activate(g, index: best.index, raise: false)
                }
            }

            if refreshTitles {
                var changed = false
                for w in g.windows where w.refreshTitle() { changed = true }
                if changed { g.bar.tabView.needsDisplay = true }
            }

            let a = g.active
            guard let zi = z[a.wid],
                  AX.bool(a.element, "AXFullScreen") != true,
                  var f = AX.frame(a.element) else {
                if g.bar.isVisible { g.bar.orderOut(nil) }
                continue
            }

            if f != g.frame {
                g.frame = f
                g.needsConform = true
                // Keep the tabs behind in step while the window is being moved or resized,
                // so they don't peek out around it.
                let back = backgroundFrame(for: f)
                for w in g.windows where w !== a { follow(w, to: back) }
            } else if g.needsConform && !mouseDown {
                // Settled: make room for the tab bar under the menu bar, then stack the other tabs behind.
                let top = topLimitAX(for: f) + tabBarHeight
                if f.minY < top {
                    let delta = top - f.minY
                    f.origin.y = top
                    f.size.height = max(160, f.height - delta)
                    AX.apply(a.element, f)
                    f = AX.frame(a.element) ?? f
                    g.frame = f
                }
                conform(g, to: f, except: a)
                g.needsConform = false
            }

            g.bar.attach(above: a.wid, windowAX: g.frame, barAX: g.barFrameAX,
                         reorder: z[CGWindowID(g.bar.windowNumber)] != zi - 1)
        }
    }

    /// Sends a background tab towards `f` without waiting; repeated calls just update the target.
    private func follow(_ w: ManagedWindow, to f: CGRect) {
        let fol: Follower
        if let existing = followers[w.wid] {
            fol = existing
        } else {
            fol = Follower()
            followers[w.wid] = fol
        }
        fol.lock.lock()
        fol.target = f
        let start = !fol.running
        if start { fol.running = true }
        fol.lock.unlock()
        guard start else { return }

        let el = w.element
        axQueue.async {
            var applied: CGRect?
            while true {
                fol.lock.lock()
                guard let t = fol.target, t != applied else {
                    fol.running = false
                    fol.lock.unlock()
                    return
                }
                fol.lock.unlock()
                AX.apply(el, t, verify: false)
                applied = t
            }
        }
    }

    /// Resizes every tab behind the active one to `f`, in parallel and off the main thread.
    /// Each window is checked afterwards and retried, since busy apps sometimes ignore the first request.
    private func conform(_ g: TabGroup, to front: CGRect, except a: ManagedWindow) {
        let f = backgroundFrame(for: front)
        let gen = g.sync.next()
        let sync = g.sync
        for w in g.windows where w !== a {
            let el = w.element
            axQueue.async {
                for attempt in 0..<4 {
                    guard sync.isCurrent(gen) else { return }
                    if AX.apply(el, f) { return }
                    usleep(useconds_t(60_000 * (attempt + 1)))
                }
            }
        }
    }

    // MARK: - Tab operations

    func activate(_ g: TabGroup, index: Int, raise: Bool) {
        guard g.windows.indices.contains(index) else { return }
        g.activeIndex = index
        let w = g.active
        AX.apply(w.element, g.frame)   // grow the new front tab to full size first
        if raise {
            w.raise()
            g.ignoreStackingUntil = Date().addingTimeInterval(0.6)
        }
        g.bar.tabView.needsDisplay = true
        // Then tuck the previous front tab in, once it is safely behind.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.groups.contains(where: { $0 === g }), g.active === w else { return }
            self.conform(g, to: g.frame, except: w)
        }
    }

    /// Re-applies the background layout to every group (after the shadow setting changes).
    func relayoutAll() {
        for g in groups { conform(g, to: g.frame, except: g.active) }
    }

    func cycle(_ g: TabGroup, by delta: Int) {
        let n = g.windows.count
        guard n > 0 else { return }
        activate(g, index: ((g.activeIndex + delta) % n + n) % n, raise: true)
        tick()
    }

    func move(_ g: TabGroup, from: Int, to: Int) {
        guard g.windows.indices.contains(from), g.windows.indices.contains(to), from != to else { return }
        let activeWid = g.active.wid
        let w = g.windows.remove(at: from)
        g.windows.insert(w, at: to)
        g.activeIndex = g.index(of: activeWid) ?? 0
        g.bar.tabView.needsDisplay = true
    }

    /// Adds `w` (and, if it is itself grouped, all of its tabs) to the group of `target`.
    func join(_ w: ManagedWindow, onto target: ManagedWindow) {
        if let g = group(containing: target.wid) {
            join(w, into: g)
            return
        }
        guard w.wid != target.wid, let f = AX.frame(target.element) else { return }
        let g = TabGroup(windows: [target], frame: f)
        groups.append(g)
        join(w, into: g)
    }

    func join(_ w: ManagedWindow, into g: TabGroup) {
        guard !g.contains(w.wid) else { return }
        var incoming = [w]
        if let source = group(containing: w.wid) {
            incoming = source.windows
            source.bar.orderOut(nil)
            groups.removeAll { $0 === source }
        }
        g.windows.append(contentsOf: incoming)
        g.needsConform = true
        activate(g, index: g.index(of: w.wid) ?? g.windows.count - 1, raise: true)
        tick()
    }

    /// Ungrouped, non-minimised windows per app, for apps that have at least two.
    func appsWithGroupableWindows() -> [(app: NSRunningApplication, windows: [ManagedWindow])] {
        var byPid: [pid_t: [ManagedWindow]] = [:]
        for w in ungroupedWindows() where AX.bool(w.element, kAXMinimizedAttribute) != true {
            byPid[w.pid, default: []].append(w)
        }
        return byPid.compactMap { pid, wins in
            guard wins.count >= 2, let app = NSRunningApplication(processIdentifier: pid) else { return nil }
            return (app, wins)
        }.sorted { ($0.app.localizedName ?? "") < ($1.app.localizedName ?? "") }
    }

    /// Puts every ungrouped window of one app into a single tab group, around its frontmost window.
    func groupAllWindows(ofPid pid: pid_t) {
        guard let entry = appsWithGroupableWindows().first(where: { $0.app.processIdentifier == pid }) else {
            NSSound.beep()
            return
        }
        var z: [CGWindowID: Int] = [:]
        for (i, w) in onScreenWindows().enumerated() where z[w.wid] == nil { z[w.wid] = i }
        let ordered = entry.windows.sorted { (z[$0.wid] ?? Int.max) < (z[$1.wid] ?? Int.max) }
        guard let front = ordered.first, let f = AX.frame(front.element) else { return }

        let g = TabGroup(windows: ordered, frame: f)
        g.activeIndex = 0
        g.needsConform = true
        groups.append(g)
        activate(g, index: 0, raise: true)
        tick()
    }

    /// Adds every ungrouped, non-minimised window of one app to an existing group.
    func joinAllWindows(ofPid pid: pid_t, into g: TabGroup) {
        guard let entry = appsWithGroupableWindows().first(where: { $0.app.processIdentifier == pid }),
              let first = entry.windows.first else {
            NSSound.beep()
            return
        }
        g.windows.append(contentsOf: entry.windows.filter { !g.contains($0.wid) })
        g.needsConform = true
        activate(g, index: g.index(of: first.wid) ?? g.activeIndex, raise: true)
        tick()
    }

    /// Pulls one tab out into its own free window. `at` is an AX-coordinate point for its top-left.
    func detach(_ g: TabGroup, index: Int, at point: CGPoint? = nil) {
        guard g.windows.indices.contains(index) else { return }
        let activeWid = g.active.wid
        let w = g.windows.remove(at: index)
        var origin = point ?? CGPoint(x: g.frame.minX + 48, y: g.frame.minY + 48)
        origin.y = max(origin.y, topLimitAX(for: CGRect(origin: origin, size: g.frame.size)))
        AX.setFrame(w.element, CGRect(origin: origin, size: g.frame.size))   // full size again

        if g.windows.count < 2 {
            dissolve(g, cascade: false)
        } else {
            g.activeIndex = g.index(of: activeWid) ?? min(index, g.windows.count - 1)
            activate(g, index: g.activeIndex, raise: true)
        }
        w.raise()
        tick()
    }

    func close(_ g: TabGroup, index: Int) {
        guard g.windows.indices.contains(index) else { return }
        g.windows[index].close()   // the sync loop removes it once the window is really gone
    }

    func dissolve(_ g: TabGroup, cascade: Bool) {
        NSLog("Sheaf: ungrouping \(g.windows.count) window(s)\(cascade ? " by request" : " automatically")")
        g.bar.orderOut(nil)
        groups.removeAll { $0 === g }
        _ = g.sync.next()   // cancel any background resizing still in flight
        let f = g.frame
        guard cascade else {
            // Give any tucked-in windows their full size back.
            for w in g.windows { AX.apply(w.element, f) }
            return
        }
        // Full size again, fanned out so it is obvious they are separate.
        for (i, w) in g.windows.enumerated() where w !== g.active {
            let step = CGFloat(i + 1) * 32
            AX.setFrame(w.element, CGRect(x: f.minX + step, y: f.minY + step, width: f.width, height: f.height))
        }
    }

    func dissolveAll() {
        for g in groups { dissolve(g, cascade: true) }
    }
}

// MARK: - Drag a window onto another to group them

final class DragTracker {
    enum DropTarget {
        case group(TabGroup)
        case window(ManagedWindow, CGRect)
    }

    private var candidate: ManagedWindow?
    private var startFrame = CGRect.zero
    private var moving = false
    private var target: DropTarget?
    private var lastSample: TimeInterval = 0
    private let highlight = HighlightPanel()

    // Hold-to-group: which title bar the cursor is resting on, and since when.
    private var hoverWid: CGWindowID?
    private var hoverWindow: ManagedWindow?
    private var hoverAnchor = NSPoint.zero
    private var hoverStart: TimeInterval = 0
    private var hoverArmed = false
    private var hoverTimer: Timer?

    func start() {
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .flagsChanged]) {
            [weak self] event in self?.handle(event)
        }
    }

    private func reset() {
        candidate = nil
        moving = false
        target = nil
        clearHover()
        hoverTimer?.invalidate()
        hoverTimer = nil
        highlight.orderOut(nil)
    }

    private func clearHover() {
        hoverWid = nil
        hoverWindow = nil
        hoverArmed = false
    }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            reset()

        case .leftMouseDragged:
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastSample > 0.03 else { return }
            lastSample = now
            // Poll groups at drag speed (not just a few times a second) so tabs follow resizes closely.
            if !moving && !GroupManager.shared.groups.isEmpty { GroupManager.shared.tick() }
            if !moving {
                // A window drag = the focused window's origin changes while its size does not.
                guard let w = ManagedWindow.focused(), let f = AX.frame(w.element) else { return }
                if candidate?.wid != w.wid || f.size != startFrame.size {
                    candidate = w
                    startFrame = f
                    return
                }
                guard f.origin != startFrame.origin else { return }
                moving = true
                // Mouse events stop while the cursor rests, so a timer notices the hold.
                let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                    guard let self, self.moving else { return }
                    self.updateTarget()
                }
                RunLoop.main.add(t, forMode: .common)
                hoverTimer = t
            }
            GroupManager.shared.tick()
            updateTarget()

        case .flagsChanged:
            if moving { updateTarget() }

        case .leftMouseUp:
            // A resize or move just ended: sync the group right away instead of on the next poll.
            for delay in [0.03, 0.2] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { GroupManager.shared.tick() }
            }
            let drop = moving ? target : nil
            let dragged = candidate
            reset()
            guard let drop, let dragged else { return }
            // Let the window server finish the drag before we move things.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                switch drop {
                case .group(let g): GroupManager.shared.join(dragged, into: g)
                case .window(let w, _): GroupManager.shared.join(dragged, onto: w)
                }
            }

        default:
            break
        }
    }

    private func updateTarget() {
        guard let dragged = candidate else { return }
        let manager = GroupManager.shared
        let p = axPoint(fromCocoa: NSEvent.mouseLocation)
        let source = manager.group(containing: dragged.wid)
        var found: DropTarget?
        var pending: DropTarget?   // hovered, but the hold countdown has not finished

        // Existing tab bars always accept a drop.
        for g in manager.groups where g !== source && g.bar.isVisible {
            if g.barFrameAX.insetBy(dx: 0, dy: -4).contains(p) {
                found = .group(g)
                break
            }
        }

        // Title bars of other windows accept a drop once the cursor has rested on them for a moment
        // (or immediately while Shift is held).
        if found == nil {
            let me = getpid()
            var hovered: (wid: CGWindowID, target: DropTarget)?
            for info in onScreenWindows() {
                guard info.layer == 0, info.pid != me, info.wid != dragged.wid,
                      !(source?.contains(info.wid) ?? false),
                      info.bounds.width > 120, info.bounds.height > 80,
                      info.bounds.contains(p) else { continue }
                if p.y - info.bounds.minY <= 44 {
                    if let g = manager.group(containing: info.wid) {
                        hovered = (info.wid, .group(g))
                    } else {
                        if hoverWindow?.wid != info.wid {
                            hoverWindow = ManagedWindow.find(wid: info.wid, pid: info.pid)
                        }
                        if let w = hoverWindow { hovered = (info.wid, .window(w, info.bounds)) }
                    }
                }
                break   // only the topmost window under the cursor counts
            }

            if let hovered {
                let now = ProcessInfo.processInfo.systemUptime
                let mouse = NSEvent.mouseLocation
                let drifted = hypot(mouse.x - hoverAnchor.x, mouse.y - hoverAnchor.y) > 14
                if hoverWid != hovered.wid || (!hoverArmed && drifted) {
                    // New title bar, or still moving: restart the countdown.
                    hoverWid = hovered.wid
                    hoverAnchor = mouse
                    hoverStart = now
                    hoverArmed = false
                }
                if Prefs.holdToGroup && now - hoverStart >= Prefs.holdDelay { hoverArmed = true }
                if hoverArmed || NSEvent.modifierFlags.contains(.shift) {
                    found = hovered.target
                } else if Prefs.holdToGroup {
                    pending = hovered.target
                }
            } else {
                clearHover()
            }
        } else {
            clearHover()
        }

        target = found
        // Faint outline while counting down, solid highlight once letting go will group.
        switch found ?? pending {
        case .group(let g)?:
            highlight.show(over: g.frame.union(g.barFrameAX), armed: found != nil)
        case .window(_, let bounds)?:
            highlight.show(over: bounds, armed: found != nil)
        case nil:
            highlight.orderOut(nil)
        }
    }
}

/// Translucent overlay shown over the window a drag would be grouped with.
final class HighlightPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let v = NSView()
        v.wantsLayer = true
        v.layer?.cornerRadius = 10
        v.layer?.borderWidth = 3
        v.layer?.borderColor = NSColor.controlAccentColor.cgColor
        v.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
        contentView = v
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(over axRect: CGRect, armed: Bool) {
        let accent = NSColor.controlAccentColor
        contentView?.layer?.borderWidth = armed ? 3 : 1.5
        contentView?.layer?.borderColor = accent.withAlphaComponent(armed ? 1 : 0.55).cgColor
        contentView?.layer?.backgroundColor = accent.withAlphaComponent(armed ? 0.20 : 0.04).cgColor
        let r = cocoaRect(fromAX: axRect)
        if frame != r { setFrame(r, display: true) }
        if !isVisible { orderFrontRegardless() }
    }
}
