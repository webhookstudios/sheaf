import Cocoa

/// Tab bar colours. Each part is either the built-in look (nil) or a colour the user picked.
/// Choices are saved in UserDefaults, so they survive quitting, restarts and rebuilds.
enum Theme {
    enum Part: String, CaseIterable {
        case bar = "theme.barColor"
        case activeTab = "theme.activeTabColor"
        case inactiveTab = "theme.inactiveTabColor"

        var menuTitle: String {
            switch self {
            case .bar: return "Bar Background"
            case .activeTab: return "Active Tab"
            case .inactiveTab: return "Background Tabs"
            }
        }

        var defaultTitle: String {
            switch self {
            case .bar: return "Translucent (Default)"
            case .activeTab: return "Default"
            case .inactiveTab: return "None (Default)"
            }
        }
    }

    static let presets: [(String, NSColor)] = [
        ("Graphite", NSColor(srgbRed: 0.24, green: 0.24, blue: 0.26, alpha: 1)),
        ("Slate Blue", NSColor(srgbRed: 0.20, green: 0.33, blue: 0.55, alpha: 1)),
        ("Ocean", NSColor(srgbRed: 0.16, green: 0.52, blue: 0.85, alpha: 1)),
        ("Forest", NSColor(srgbRed: 0.18, green: 0.48, blue: 0.32, alpha: 1)),
        ("Plum", NSColor(srgbRed: 0.45, green: 0.26, blue: 0.58, alpha: 1)),
        ("Rose", NSColor(srgbRed: 0.85, green: 0.35, blue: 0.48, alpha: 1)),
        ("Amber", NSColor(srgbRed: 0.95, green: 0.65, blue: 0.20, alpha: 1)),
        ("Paper", NSColor(srgbRed: 0.96, green: 0.95, blue: 0.92, alpha: 1)),
    ]

    static func color(_ part: Part) -> NSColor? {
        guard let comps = UserDefaults.standard.array(forKey: part.rawValue) as? [Double], comps.count == 4 else { return nil }
        return NSColor(srgbRed: comps[0], green: comps[1], blue: comps[2], alpha: comps[3])
    }

    static func set(_ part: Part, _ color: NSColor?) {
        if let c = color?.usingColorSpace(.sRGB) {
            UserDefaults.standard.set([c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent].map(Double.init),
                                      forKey: part.rawValue)
        } else {
            UserDefaults.standard.removeObject(forKey: part.rawValue)
        }
        changed()
    }

    static func resetAll() {
        for p in Part.allCases { UserDefaults.standard.removeObject(forKey: p.rawValue) }
        changed()
    }

    static var isCustomised: Bool { Part.allCases.contains { color($0) != nil } }

    /// Redraws every tab bar.
    static func changed() {
        for g in GroupManager.shared.groups {
            g.bar.tabView.needsDisplay = true
            g.bar.corners.contentView?.needsDisplay = true
            g.bar.corners.contentView?.subviews.forEach { $0.needsDisplay = true }
        }
    }

    /// Black or white, whichever reads better on `color` (blended over `under` if translucent).
    static func textColor(on color: NSColor, secondary: Bool = false) -> NSColor {
        let c = color.usingColorSpace(.sRGB) ?? color
        func lin(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let lum = 0.2126 * lin(c.redComponent) + 0.7152 * lin(c.greenComponent) + 0.0722 * lin(c.blueComponent)
        // A mostly transparent colour leaves the system text colour in charge.
        if c.alphaComponent < 0.45 { return secondary ? .secondaryLabelColor : .labelColor }
        let base: NSColor = lum > 0.4 ? .black : .white
        return base.withAlphaComponent(secondary ? 0.62 : 0.92)
    }

    /// Small round swatch for menus.
    static func swatch(_ color: NSColor?) -> NSImage {
        NSImage(size: NSSize(width: 14, height: 14), flipped: false) { r in
            let path = NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1))
            if let color {
                color.setFill()
                path.fill()
            } else {
                // Default look: half light, half dark.
                NSGraphicsContext.saveGraphicsState()
                path.addClip()
                NSColor(white: 0.92, alpha: 1).setFill()
                r.fill()
                NSColor(white: 0.35, alpha: 1).setFill()
                NSBezierPath(rect: NSRect(x: r.midX, y: r.minY, width: r.width / 2, height: r.height)).fill()
                NSGraphicsContext.restoreGraphicsState()
            }
            NSColor(white: 0, alpha: 0.3).setStroke()
            path.lineWidth = 0.5
            path.stroke()
            return true
        }
    }
}

/// Paints the custom bar colour into the corner fillets so they match the bar.
final class CornerTintView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        guard let color = Theme.color(.bar) else { return }
        let r = CornerFillPanel.radius
        let w = bounds.width
        color.setFill()
        let left = NSBezierPath()
        left.move(to: NSPoint(x: 0, y: 0))
        left.line(to: NSPoint(x: 0, y: r))
        left.line(to: NSPoint(x: r, y: r))
        left.appendArc(withCenter: NSPoint(x: r, y: 0), radius: r, startAngle: 90, endAngle: 180, clockwise: false)
        left.close()
        left.fill()
        let right = NSBezierPath()
        right.move(to: NSPoint(x: w, y: 0))
        right.line(to: NSPoint(x: w, y: r))
        right.line(to: NSPoint(x: w - r, y: r))
        right.appendArc(withCenter: NSPoint(x: w - r, y: 0), radius: r, startAngle: 90, endAngle: 0, clockwise: true)
        right.close()
        right.fill()
    }
}

/// Opens the system colour picker for one part and applies changes live.
final class ThemeColorPicker: NSObject {
    static let shared = ThemeColorPicker()
    private var part: Theme.Part?

    func pick(_ part: Theme.Part) {
        self.part = part
        let panel = NSColorPanel.shared
        panel.showsAlpha = true            // lower the opacity for a see-through colour
        panel.setTarget(nil)
        panel.color = Theme.color(part) ?? defaultStart(part)
        panel.title = "Sheaf — \(part.menuTitle)"
        panel.setTarget(self)
        panel.setAction(#selector(colorChanged(_:)))
        panel.isContinuous = true
        NSApp.activate(ignoringOtherApps: true)
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    private func defaultStart(_ part: Theme.Part) -> NSColor {
        switch part {
        case .bar: return NSColor(srgbRed: 0.24, green: 0.24, blue: 0.26, alpha: 0.85)
        case .activeTab: return .white
        case .inactiveTab: return NSColor(white: 0.5, alpha: 0.25)
        }
    }

    @objc private func colorChanged(_ sender: NSColorPanel) {
        guard let part else { return }
        Theme.set(part, sender.color)
    }
}

extension NSColor {
    func isClose(to other: NSColor) -> Bool {
        guard let a = usingColorSpace(.sRGB), let b = other.usingColorSpace(.sRGB) else { return false }
        return abs(a.redComponent - b.redComponent) < 0.01 && abs(a.greenComponent - b.greenComponent) < 0.01
            && abs(a.blueComponent - b.blueComponent) < 0.01 && abs(a.alphaComponent - b.alphaComponent) < 0.01
    }
}
