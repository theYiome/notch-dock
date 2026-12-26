import AppKit
import IOKit.ps

/// The charge, or nil on a Mac without a battery.
struct Battery: Equatable {
    var percent: Int, pluggedIn: Bool, saving = false

    static var now: Battery? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for s in sources {
            guard let d = IOPSGetPowerSourceDescription(info, s)?.takeUnretainedValue() as? [String: Any], d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let charge = d[kIOPSCurrentCapacityKey] as? Int, let full = d[kIOPSMaxCapacityKey] as? Int, full > 0 else { continue }
            return Battery(percent: min(100, max(0, charge * 100 / full)), pluggedIn: d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue, saving: ProcessInfo.processInfo.isLowPowerModeEnabled)
        }
        return nil
    }
}

/// Battery and time, as macOS would show them if full screen didn't hide them.
final class StatusView: NSView {
    var battery: Battery?, time = ""
    private let body = NSSize(width: 27, height: 13), margin: CGFloat = 11, gap: CGFloat = 10
    private var batteryWidth: CGFloat { battery == nil ? 0 : body.width + 2.6 + gap }
    private var timeText: NSAttributedString { text(time, 13, .medium, .white) }
    var idealWidth: CGFloat { (2 * margin + batteryWidth + timeText.size().width).rounded(.up) }

    private func text(_ s: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight), .foregroundColor: color])
    }
    /// Centers the digits themselves, not the line with its room for descenders.
    private func center(_ s: NSAttributedString, in r: NSRect) {
        let font = s.attribute(.font, at: 0, effectiveRange: nil) as! NSFont
        s.draw(with: NSPoint(x: r.midX - s.size().width / 2, y: r.midY - font.capHeight / 2).rect, options: [])
    }

    override func draw(_ dirty: NSRect) {
        if let battery { draw(battery, in: NSRect(x: margin, y: bounds.midY - body.height / 2, width: body.width, height: body.height)) }
        guard !time.isEmpty else { return }
        center(timeText, in: NSRect(x: margin + batteryWidth, y: 0, width: timeText.size().width, height: bounds.height))
    }
    /// Filled up to the charge, with the number on top: dark on the white part, white on the rest.
    private func draw(_ b: Battery, in r: NSRect) {
        let color: NSColor? = b.pluggedIn ? .systemGreen : b.percent <= 20 ? .systemRed : b.saving ? .systemYellow : nil
        let shape = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4), empty = NSColor.white.withAlphaComponent(0.38)
        let filled = NSRect(x: r.minX, y: r.minY, width: r.width * CGFloat(b.percent) / 100, height: r.height)
        empty.setFill(); shape.fill()
        if b.percent >= 100 { (color ?? .white).setFill() }
        NSBezierPath(roundedRect: NSRect(x: r.maxX + 1, y: r.midY - 2.2, width: 1.6, height: 4.4), xRadius: 0.8, yRadius: 0.8).fill()
        center(text("\(b.percent)", 10, .bold, .white), in: r)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip(); filled.clip()
        (color ?? .white).setFill(); r.fill()
        center(text("\(b.percent)", 10, .bold, color == nil || color == .systemYellow ? .black : .white), in: r)
        NSGraphicsContext.restoreGraphicsState()
    }
}
private extension NSPoint { var rect: NSRect { NSRect(origin: self, size: .zero) } }

/// Points to the next desktop on one side, with the icons of the apps there.
final class PeekView: NSView {
    var apps: [pid_t]?, onLeft = true
    private let size: CGFloat = 18, step: CGFloat = 21, arrow: CGFloat = 13
    private var count: Int { min(3, max(1, apps?.count ?? 0)) }
    var idealWidth: CGFloat { arrow + CGFloat(count) * step }

    override func draw(_ dirty: NSRect) {
        guard let apps else { return }
        func place(_ x: CGFloat, _ width: CGFloat) -> CGFloat { onLeft ? x : bounds.width - x - width }
        let tip = NSBezierPath(), x0 = place(2, 5) + (onLeft ? 5 : 0), x1 = x0 + (onLeft ? -5 : 5)
        tip.move(to: NSPoint(x: x0, y: bounds.midY + 5)); tip.line(to: NSPoint(x: x1, y: bounds.midY)); tip.line(to: NSPoint(x: x0, y: bounds.midY - 5))
        tip.lineWidth = 1.8; tip.lineCapStyle = .round; tip.lineJoinStyle = .round
        NSColor.white.setStroke(); tip.stroke()
        if apps.isEmpty { // A desktop without windows.
            let r = NSRect(x: place(arrow + 1, size - 2), y: bounds.midY - 5.5, width: size - 2, height: 11), o = NSBezierPath(roundedRect: r.insetBy(dx: 0.6, dy: 0.6), xRadius: 2.5, yRadius: 2.5)
            o.lineWidth = 1.2; NSColor.white.withAlphaComponent(0.7).setStroke(); o.stroke()
        }
        for (i, pid) in apps.prefix(3).enumerated() {
            NSRunningApplication(processIdentifier: pid)?.icon?.draw(in: NSRect(x: place(arrow + CGFloat(i) * step, size), y: bounds.midY - size / 2, width: size, height: size))
        }
    }
}

/// Something small beside the icons that is there only while they are dimmed in full screen. Clicks go through it.
final class QuietPanel: NSPanel {
    private var isShown = false

    init(_ view: NSView, frosted: Bool) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        Strip.setUp(self)
        ignoresMouseEvents = true; alphaValue = 0
        let base = frosted ? Strip.makeFrost() : NSView()
        contentView = base
        view.autoresizingMask = [.width, .height]
        base.addSubview(view)
    }
    override var canBecomeKey: Bool { false }
    override func constrainFrameRect(_ r: NSRect, to s: NSScreen?) -> NSRect { r }

    /// Nil hides it.
    func show(at place: NSRect?) {
        if let place {
            if frame != place { setFrame(place, display: true) }
            if !isVisible { orderFrontRegardless(); FixedLayer.add(self) }
        }
        guard (place != nil) != isShown else { return }
        isShown = place != nil
        NSAnimationContext.runAnimationGroup { $0.duration = isShown ? 0.4 : 0.15; animator().alphaValue = isShown ? dimmedAlpha : 0 }
    }
}

/// What one screen shows while its icons are dimmed: battery and time beside the icons, and in the corners
/// what a swipe to the left or right would bring.
final class QuietBar {
    private let status = StatusView(), left = PeekView(), right = PeekView()
    private let statusPanel: QuietPanel, leftPanel: QuietPanel, rightPanel: QuietPanel
    private let clock: DateFormatter = { let f = DateFormatter(); f.locale = .autoupdatingCurrent; f.dateStyle = .none; f.timeStyle = .short; return f }()

    init() {
        statusPanel = QuietPanel(status, frosted: true); leftPanel = QuietPanel(left, frosted: false); rightPanel = QuietPanel(right, frosted: false)
    }
    func hide() { [statusPanel, leftPanel, rightPanel].forEach { $0.show(at: nil) } }
    func close() { [statusPanel, leftPanel, rightPanel].forEach { $0.orderOut(nil) } }

    /// Call often: it only draws what changed. `icons` is the span our icons take up.
    func show(besides icons: ClosedRange<CGFloat>, y: CGFloat, height: CGFloat, on screen: NSScreen, _ desktops: Desktops) {
        let time = clock.string(from: Date()), battery = Battery.now, f = screen.frame, corner: CGFloat = 14
        if time != status.time || battery != status.battery { status.time = time; status.battery = battery; status.needsDisplay = true }
        for (v, apps, onLeft) in [(left, desktops.previous, true), (right, desktops.next, false)] where v.apps != apps || v.onLeft != onLeft { v.apps = apps; v.onLeft = onLeft; v.needsDisplay = true }
        // Whatever doesn't fit is left out: the time matters more than the corners.
        let s = NSRect(x: icons.upperBound + 8, y: y, width: status.idealWidth, height: height), fits = s.maxX <= f.maxX - corner
        let l = NSRect(x: f.minX + corner, y: y, width: left.idealWidth, height: height), r = NSRect(x: f.maxX - corner - right.idealWidth, y: y, width: right.idealWidth, height: height)
        statusPanel.show(at: fits ? s : nil)
        leftPanel.show(at: left.apps != nil && l.maxX + 8 <= icons.lowerBound ? l : nil)
        rightPanel.show(at: right.apps != nil && r.minX - 8 >= (fits ? s.maxX : icons.upperBound) ? r : nil)
    }
}
