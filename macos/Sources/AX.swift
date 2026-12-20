import Cocoa
import ApplicationServices

// Private but long-stable call that maps an accessibility window to its window-server ID.
@_silgen_name("_AXUIElementGetWindow") @discardableResult
func _AXUIElementGetWindow(_ element: AXUIElement, _ wid: UnsafeMutablePointer<CGWindowID>) -> AXError

/// Thin wrappers over the Accessibility C API. All rects/points are in "AX coordinates":
/// global, origin at the top-left of the primary display, y growing downward.
enum AX {
    private static func copy(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success else { return nil }
        return v
    }

    static func string(_ el: AXUIElement, _ name: String) -> String? { copy(el, name) as? String }
    static func bool(_ el: AXUIElement, _ name: String) -> Bool? { copy(el, name) as? Bool }

    static func element(_ el: AXUIElement, _ name: String) -> AXUIElement? {
        guard let v = copy(el, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func elements(_ el: AXUIElement, _ name: String) -> [AXUIElement] {
        (copy(el, name) as? [AXUIElement]) ?? []
    }

    static func frame(_ el: AXUIElement) -> CGRect? {
        guard let p = copy(el, kAXPositionAttribute), let s = copy(el, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &pt)
        AXValueGetValue(s as! AXValue, .cgSize, &sz)
        return CGRect(origin: pt, size: sz)
    }

    static func setPosition(_ el: AXUIElement, _ p: CGPoint) {
        var p = p
        if let v = AXValueCreate(.cgPoint, &p) {
            AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, v)
        }
    }

    static func setSize(_ el: AXUIElement, _ s: CGSize) {
        var s = s
        if let v = AXValueCreate(.cgSize, &s) {
            AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, v)
        }
    }

    static func setFrame(_ el: AXUIElement, _ r: CGRect) {
        // size → position → size copes with moves between displays of different sizes
        setSize(el, r.size)
        setPosition(el, r.origin)
        setSize(el, r.size)
    }

    /// Moves/resizes only what differs, so most updates are a single fast call.
    /// Returns true when the window ended up where it was asked to be.
    @discardableResult
    static func apply(_ el: AXUIElement, _ r: CGRect, verify: Bool = true) -> Bool {
        guard let cur = frame(el) else {
            setFrame(el, r)
            return false
        }
        let sameSize = abs(cur.width - r.width) < 1 && abs(cur.height - r.height) < 1
        let samePos = abs(cur.minX - r.minX) < 1 && abs(cur.minY - r.minY) < 1
        if sameSize && samePos { return true }
        if sameSize {
            setPosition(el, r.origin)
        } else if samePos {
            setSize(el, r.size)
        } else if !verify {
            // Live follow: two calls are enough while the user is still dragging.
            setPosition(el, r.origin)
            setSize(el, r.size)
        } else {
            setFrame(el, r)
        }
        guard verify else { return true }
        return frame(el).map { abs($0.minX - r.minX) < 1 && abs($0.minY - r.minY) < 1
            && abs($0.width - r.width) < 1 && abs($0.height - r.height) < 1 } ?? false
    }

    static func setBool(_ el: AXUIElement, _ name: String, _ value: Bool) {
        AXUIElementSetAttributeValue(el, name as CFString, value ? kCFBooleanTrue : kCFBooleanFalse)
    }

    static func windowID(_ el: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(el, &id) == .success && id != 0 ? id : nil
    }

    /// True once the window itself has gone away (not merely a busy app).
    static func isDestroyed(_ el: AXUIElement) -> Bool {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &v) == .invalidUIElement
    }
}

// MARK: - Coordinate helpers

var primaryScreenHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

func cocoaRect(fromAX r: CGRect) -> NSRect {
    NSRect(x: r.minX, y: primaryScreenHeight - r.maxY, width: r.width, height: r.height)
}

func axPoint(fromCocoa p: NSPoint) -> CGPoint {
    CGPoint(x: p.x, y: primaryScreenHeight - p.y)
}

/// Lowest y (AX coords) a window may occupy on the display that holds `f` — i.e. just under the menu bar.
func topLimitAX(for f: CGRect) -> CGFloat {
    let c = cocoaRect(fromAX: f)
    let center = NSPoint(x: c.midX, y: c.midY)
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main else { return 0 }
    return primaryScreenHeight - screen.visibleFrame.maxY
}

// MARK: - Window server snapshot

struct ScreenWindow {
    let wid: CGWindowID
    let pid: pid_t
    let layer: Int
    let bounds: CGRect   // AX coordinates
}

/// Every on-screen window, front to back.
func onScreenWindows() -> [ScreenWindow] {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return [] }
    return list.compactMap { d in
        guard let n = d[kCGWindowNumber as String] as? Int,
              let pid = d[kCGWindowOwnerPID as String] as? Int,
              let layer = d[kCGWindowLayer as String] as? Int,
              let b = d[kCGWindowBounds as String] as? NSDictionary,
              let r = CGRect(dictionaryRepresentation: b) else { return nil }
        return ScreenWindow(wid: CGWindowID(n), pid: pid_t(pid), layer: layer, bounds: r)
    }
}

/// True while the window server still knows this window, on any Space, hidden or not.
func windowServerHas(_ wid: CGWindowID) -> Bool {
    guard let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, wid) as? [[String: Any]] else { return false }
    return list.contains { ($0[kCGWindowNumber as String] as? Int) == Int(wid) }
}

// MARK: - A window belonging to some other app

final class ManagedWindow {
    /// Can be swapped for a fresh handle if the app replaces its accessibility object for this window.
    private(set) var element: AXUIElement
    let pid: pid_t
    let wid: CGWindowID
    private var missedChecks = 0
    private(set) var title: String = ""

    init(element: AXUIElement, pid: pid_t, wid: CGWindowID) {
        self.element = element
        self.pid = pid
        self.wid = wid
        refreshTitle()
    }

    var app: NSRunningApplication? { NSRunningApplication(processIdentifier: pid) }
    var appName: String { app?.localizedName ?? "App" }

    lazy var icon: NSImage = {
        let img = (app?.icon?.copy() as? NSImage) ?? NSImage(named: NSImage.applicationIconName) ?? NSImage()
        img.size = NSSize(width: 16, height: 16)
        return img
    }()

    var menuTitle: String {
        title.isEmpty || title == appName ? appName : "\(appName) — \(title)"
    }

    /// Returns true if the title changed.
    @discardableResult
    func refreshTitle() -> Bool {
        let t = AX.string(element, kAXTitleAttribute) ?? ""
        let new = t.isEmpty ? appName : t
        defer { title = new }
        return new != title
    }

    /// Why this window should leave its group, or nil while it still exists.
    /// A window only counts as closed once the window server itself no longer has it, on two checks
    /// in a row. Stale accessibility handles (common after sleep, Space switches, full screen or
    /// app updates) are re-fetched instead of being mistaken for a closed window.
    func closedReason() -> String? {
        guard let app, !app.isTerminated else { return "app quit" }
        if !AX.isDestroyed(element) {
            missedChecks = 0
            return nil
        }
        if let fresh = ManagedWindow.find(wid: wid, pid: pid) {
            element = fresh.element
            missedChecks = 0
            NSLog("Sheaf: refreshed stale handle for \(appName) window \(wid)")
            return nil
        }
        if windowServerHas(wid) {
            missedChecks = 0   // still exists, just not reachable right now (e.g. another Space)
            return nil
        }
        missedChecks += 1
        return missedChecks >= 2 ? "window closed" : nil
    }

    func raise() {
        if AX.bool(element, kAXMinimizedAttribute) == true {
            AX.setBool(element, kAXMinimizedAttribute, false)
        }
        if app?.isHidden == true { app?.unhide() }
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        AX.setBool(element, kAXMainAttribute, true)
        AX.setBool(AXUIElementCreateApplication(pid), kAXFrontmostAttribute, true)
        app?.activate(options: [])
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
    }

    func close() {
        if let button = AX.element(element, kAXCloseButtonAttribute) {
            AXUIElementPerformAction(button, kAXPressAction as CFString)
        }
    }

    // MARK: Lookup

    static func windows(ofPid pid: pid_t) -> [ManagedWindow] {
        let appEl = AXUIElementCreateApplication(pid)
        return AX.elements(appEl, kAXWindowsAttribute).compactMap { w in
            guard AX.string(w, kAXSubroleAttribute) == (kAXStandardWindowSubrole as String),
                  let wid = AX.windowID(w) else { return nil }
            return ManagedWindow(element: w, pid: pid, wid: wid)
        }
    }

    /// Every standard window of every regular app except this one.
    static func all() -> [ManagedWindow] {
        let me = getpid()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != me }
            .flatMap { windows(ofPid: $0.processIdentifier) }
    }

    static func find(wid: CGWindowID, pid: pid_t) -> ManagedWindow? {
        windows(ofPid: pid).first { $0.wid == wid }
    }

    /// The window the user is currently working in.
    static func focused() -> ManagedWindow? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else { return nil }
        let pid = app.processIdentifier
        let appEl = AXUIElementCreateApplication(pid)
        guard let w = AX.element(appEl, kAXFocusedWindowAttribute) ?? AX.element(appEl, kAXMainWindowAttribute),
              let wid = AX.windowID(w) else { return nil }
        return ManagedWindow(element: w, pid: pid, wid: wid)
    }
}
