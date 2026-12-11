import Cocoa

/// The strip of tabs that sits on top of a group's windows. Never takes focus away from the app below.
final class TabBarPanel: NSPanel {
    let tabView = TabBarView()
    /// Fills the transparent gaps left by the window's own rounded top corners, just below the bar.
    let corners = CornerFillPanel()

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 400, height: tabBarHeight),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .normal
        isFloatingPanel = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = true
        acceptsMouseMovedEvents = true

        let effect = NSVisualEffectView()
        effect.material = .titlebar
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 9
        effect.layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        effect.layer?.masksToBounds = true
        contentView = effect

        tabView.frame = effect.bounds
        tabView.autoresizingMask = [.width, .height]
        effect.addSubview(tabView)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func orderOut(_ sender: Any?) {
        corners.orderOut(sender)
        super.orderOut(sender)
    }

    /// Places the bar on top of the window `wid`, whose frame is `windowAX`, and fills its corner gaps.
    func attach(above wid: CGWindowID, windowAX: CGRect, barAX: CGRect, reorder: Bool) {
        let barFrame = cocoaRect(fromAX: barAX)
        if frame != barFrame { setFrame(barFrame, display: true) }
        let r = CornerFillPanel.radius
        let fillFrame = cocoaRect(fromAX: CGRect(x: windowAX.minX, y: windowAX.minY, width: windowAX.width, height: r))
        if corners.frame != fillFrame { corners.setFrame(fillFrame, display: true) }
        if reorder || !isVisible || !corners.isVisible {
            corners.order(.above, relativeTo: Int(wid))
            order(.above, relativeTo: Int(wid))   // bar sits directly on the window
        }
    }
}

/// Click-through strip the width of the window, covering only the two areas outside its rounded
/// top corners, drawn in the same material as the tab bar so bar and window join without a notch.
final class CornerFillPanel: NSPanel {
    static let radius: CGFloat = 10   // macOS window corner radius

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 100, height: Self.radius),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .normal
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none

        let effect = NSVisualEffectView()
        effect.material = .titlebar
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = Self.mask()
        let container = NSView()
        effect.autoresizingMask = [.width, .height]
        container.addSubview(effect)
        let tint = CornerTintView()
        tint.autoresizingMask = [.width, .height]
        container.addSubview(tint)
        contentView = container
        effect.frame = container.bounds
        tint.frame = container.bounds
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Two corner fillets with a transparent middle that stretches to any width.
    private static func mask() -> NSImage {
        let r = radius
        let img = NSImage(size: NSSize(width: r * 2 + 1, height: r), flipped: false) { rect in
            NSColor.black.setFill()
            let left = NSBezierPath()
            left.move(to: NSPoint(x: 0, y: 0))
            left.line(to: NSPoint(x: 0, y: r))
            left.line(to: NSPoint(x: r, y: r))
            left.appendArc(withCenter: NSPoint(x: r, y: 0), radius: r, startAngle: 90, endAngle: 180, clockwise: false)
            left.close()
            left.fill()
            let w = rect.width
            let right = NSBezierPath()
            right.move(to: NSPoint(x: w, y: 0))
            right.line(to: NSPoint(x: w, y: r))
            right.line(to: NSPoint(x: w - r, y: r))
            right.appendArc(withCenter: NSPoint(x: w - r, y: 0), radius: r, startAngle: 90, endAngle: 0, clockwise: true)
            right.close()
            right.fill()
            return true
        }
        img.capInsets = NSEdgeInsets(top: 0, left: r, bottom: 0, right: r)
        img.resizingMode = .stretch
        return img
    }
}

final class TabBarView: NSView {
    weak var group: TabGroup?

    private enum Hit: Equatable {
        case tab(Int), close(Int), plus, empty
    }

    private var hover: Hit = .empty
    private var downHit: Hit = .empty
    private var downMouse = NSPoint.zero      // screen coords
    private var downOrigin = CGPoint.zero     // window origin (AX) when the press began
    private var dragging = false
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Layout

    private var count: Int { group?.windows.count ?? 0 }

    private var tabWidth: CGFloat {
        guard count > 0 else { return 0 }
        return max(34, min(220, (bounds.width - 8 - 30) / CGFloat(count)))
    }

    private func tabRect(_ i: Int) -> NSRect {
        NSRect(x: 4 + CGFloat(i) * tabWidth, y: 3, width: tabWidth - 3, height: bounds.height - 6)
    }

    private func closeRect(_ i: Int) -> NSRect {
        let r = tabRect(i)
        return NSRect(x: r.maxX - 21, y: r.midY - 8, width: 16, height: 16)
    }

    private var plusRect: NSRect {
        NSRect(x: 4 + CGFloat(count) * tabWidth + 2, y: 4, width: 24, height: bounds.height - 8)
    }

    private func hit(_ p: NSPoint) -> Hit {
        for i in 0..<count where tabRect(i).contains(p) {
            return tabWidth >= 70 && closeRect(i).contains(p) ? .close(i) : .tab(i)
        }
        return plusRect.contains(p) ? .plus : .empty
    }

    private func tabIndex(atX x: CGFloat) -> Int {
        guard count > 0, tabWidth > 0 else { return 0 }
        return max(0, min(count - 1, Int((x - 4) / tabWidth)))
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let g = group else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let barColor = Theme.color(.bar)
        let activeColor = Theme.color(.activeTab)
        let inactiveColor = Theme.color(.inactiveTab)
        // Text and symbols drawn straight on the bar.
        let onBar = barColor.map { Theme.textColor(on: $0, secondary: true) } ?? .secondaryLabelColor
        let hoverFill = (barColor.map { Theme.textColor(on: $0) } ?? .labelColor).withAlphaComponent(0.10)

        if let barColor {
            barColor.setFill()
            bounds.fill()
        }

        for (i, w) in g.windows.enumerated() {
            let r = tabRect(i)
            let isActive = i == g.activeIndex
            let isHover = hover == .tab(i) || hover == .close(i)
            let path = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)

            let textColor: NSColor
            if isActive {
                (activeColor ?? (dark ? NSColor(white: 1, alpha: 0.20) : NSColor(white: 1, alpha: 0.95))).setFill()
                path.fill()
                NSColor(white: 0, alpha: dark ? 0.35 : 0.12).setStroke()
                path.lineWidth = 0.5
                path.stroke()
                textColor = activeColor.map { Theme.textColor(on: $0) }
                    ?? (barColor != nil && !dark ? .black : .labelColor)
            } else {
                if let inactiveColor {
                    inactiveColor.setFill()
                    path.fill()
                }
                if isHover {
                    hoverFill.setFill()
                    path.fill()
                }
                textColor = inactiveColor.map { Theme.textColor(on: $0, secondary: true) } ?? onBar
            }

            let iconRect = NSRect(x: r.minX + 7, y: r.midY - 8, width: 16, height: 16)
            w.icon.draw(in: iconRect, from: .zero, operation: .sourceOver,
                        fraction: isActive ? 1 : 0.8, respectFlipped: true, hints: nil)

            let showClose = isHover && tabWidth >= 70
            let textLeft = iconRect.maxX + 6
            let textRight = r.maxX - (showClose ? 24 : 6)
            if textRight - textLeft > 12 {
                let style = NSMutableParagraphStyle()
                style.lineBreakMode = .byTruncatingTail
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 12, weight: isActive ? .medium : .regular),
                    .foregroundColor: textColor,
                    .paragraphStyle: style,
                ]
                (w.title as NSString).draw(in: NSRect(x: textLeft, y: r.midY - 8, width: textRight - textLeft, height: 16),
                                           withAttributes: attrs)
            }

            if showClose {
                let c = closeRect(i)
                if hover == .close(i) {
                    textColor.withAlphaComponent(0.18).setFill()
                    NSBezierPath(ovalIn: c).fill()
                }
                drawCentered("✕", in: c, size: 9, color: textColor)
            }
        }

        let p = plusRect
        if hover == .plus {
            hoverFill.setFill()
            NSBezierPath(roundedRect: p, xRadius: 6, yRadius: 6).fill()
        }
        drawCentered("+", in: p, size: 17, color: onBar)
    }

    private func drawCentered(_ s: String, in rect: NSRect, size: CGFloat, color: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: .regular),
            .foregroundColor: color,
        ]
        let sz = (s as NSString).size(withAttributes: attrs)
        (s as NSString).draw(at: NSPoint(x: rect.midX - sz.width / 2, y: rect.midY - sz.height / 2 - 0.5),
                             withAttributes: attrs)
    }

    // MARK: Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: .zero,
                               options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    private func setHover(_ h: Hit) {
        if h != hover {
            hover = h
            needsDisplay = true
        }
    }

    override func mouseMoved(with event: NSEvent) { setHover(hit(convert(event.locationInWindow, from: nil))) }
    override func mouseEntered(with event: NSEvent) { setHover(hit(convert(event.locationInWindow, from: nil))) }
    override func mouseExited(with event: NSEvent) { setHover(.empty) }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        guard let g = group else { return }
        downHit = hit(convert(event.locationInWindow, from: nil))
        downMouse = NSEvent.mouseLocation
        downOrigin = g.frame.origin
        dragging = false
        if downHit == .empty {
            // Clicking the bare bar brings the group forward.
            GroupManager.shared.activate(g, index: g.activeIndex, raise: true)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let g = group else { return }
        let now = NSEvent.mouseLocation
        let dx = now.x - downMouse.x
        let dy = now.y - downMouse.y
        switch downHit {
        case .tab:
            if !dragging, hypot(dx, dy) > 5 {
                dragging = true
                NSCursor.closedHand.set()
            }
        case .empty:
            // Dragging the bare bar moves the whole group.
            AX.setPosition(g.active.element, CGPoint(x: downOrigin.x + dx, y: downOrigin.y - dy))
            GroupManager.shared.tick()
        default:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let g = group, let window else { return }
        let manager = GroupManager.shared
        defer {
            dragging = false
            NSCursor.arrow.set()
        }

        switch downHit {
        case .tab(let i):
            guard dragging else {
                manager.activate(g, index: i, raise: true)
                manager.tick()
                return
            }
            let mouse = NSEvent.mouseLocation
            if window.frame.insetBy(dx: 0, dy: -26).contains(mouse) {
                // Dropped back on the bar: reorder.
                let local = convert(window.convertPoint(fromScreen: mouse), from: nil)
                manager.move(g, from: i, to: tabIndex(atX: local.x))
            } else {
                // Pulled away from the bar: tear the tab off into its own window.
                let p = axPoint(fromCocoa: mouse)
                manager.detach(g, index: i, at: CGPoint(x: p.x - 120, y: p.y - 12))
            }
        case .close(let i):
            if hit(convert(event.locationInWindow, from: nil)) == .close(i) { manager.close(g, index: i) }
        case .plus:
            if hit(convert(event.locationInWindow, from: nil)) == .plus { showAddMenu() }
        case .empty:
            break
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard case .tab(let i) = normalized(hit(convert(event.locationInWindow, from: nil))) else { return }
        let menu = NSMenu()
        menu.addItem(item("Detach Tab", #selector(detachTab(_:)), tag: i))
        menu.addItem(item("Close Window", #selector(closeTab(_:)), tag: i))
        menu.addItem(.separator())
        menu.addItem(item("Ungroup All Tabs", #selector(ungroup(_:)), tag: i))
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    override func scrollWheel(with event: NSEvent) {
        // Scroll over the bar to flip through tabs.
        guard let g = group, event.phase == .began || event.phase == [] else { return }
        let d = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        if d != 0 { GroupManager.shared.cycle(g, by: d < 0 ? 1 : -1) }
    }

    private func normalized(_ h: Hit) -> Hit {
        if case .close(let i) = h { return .tab(i) }
        return h
    }

    // MARK: Menus

    private func item(_ title: String, _ action: Selector, tag: Int) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: "")
        it.target = self
        it.tag = tag
        return it
    }

    private func showAddMenu() {
        let menu = NSMenu()
        let candidates = GroupManager.shared.ungroupedWindows()
        if candidates.isEmpty {
            let none = NSMenuItem(title: "No other windows to add", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        } else {
            // Apps with several ungrouped windows can be added in one go.
            let apps = GroupManager.shared.appsWithGroupableWindows()
            if !apps.isEmpty {
                let appsHeader = NSMenuItem(title: "Add all windows of an app:", action: nil, keyEquivalent: "")
                appsHeader.isEnabled = false
                menu.addItem(appsHeader)
                for entry in apps {
                    let name = entry.app.localizedName ?? "App"
                    let it = NSMenuItem(title: "\(name) — \(entry.windows.count) Windows",
                                        action: #selector(addAppWindows(_:)), keyEquivalent: "")
                    it.target = self
                    it.tag = Int(entry.app.processIdentifier)
                    it.image = entry.windows.first?.icon
                    menu.addItem(it)
                }
                menu.addItem(.separator())
            }
            let header = NSMenuItem(title: "Add a single window:", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for w in candidates {
                let it = NSMenuItem(title: w.menuTitle, action: #selector(addWindow(_:)), keyEquivalent: "")
                it.target = self
                it.representedObject = w
                it.image = w.icon
                menu.addItem(it)
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: plusRect.minX, y: plusRect.maxY + 4), in: self)
    }

    @objc private func addWindow(_ sender: NSMenuItem) {
        guard let g = group, let w = sender.representedObject as? ManagedWindow else { return }
        GroupManager.shared.join(w, into: g)
    }

    @objc private func addAppWindows(_ sender: NSMenuItem) {
        guard let g = group else { return }
        GroupManager.shared.joinAllWindows(ofPid: pid_t(sender.tag), into: g)
    }

    @objc private func detachTab(_ sender: NSMenuItem) {
        guard let g = group else { return }
        GroupManager.shared.detach(g, index: sender.tag)
    }

    @objc private func closeTab(_ sender: NSMenuItem) {
        guard let g = group else { return }
        GroupManager.shared.close(g, index: sender.tag)
    }

    @objc private func ungroup(_ sender: NSMenuItem) {
        guard let g = group else { return }
        GroupManager.shared.dissolve(g, cascade: true)
    }
}
