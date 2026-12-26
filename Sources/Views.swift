import AppKit

let debug = CommandLine.arguments.contains("--debug")
let slot: CGFloat = 28, iconSize: CGFloat = 24, notchGap: CGFloat = 4, edgeGap: CGFloat = 22
let pad: CGFloat = 4                                   // Frosted background beyond the outer icons.
let dimmedAlpha: CGFloat = 0.7                        // In full screen, until the pointer comes to the top.
let graceSide: CGFloat = 22, graceBelow: CGFloat = 3, graceAbove: CGFloat = 2 // Invisible clickable margin.
let dividerGap: CGFloat = 10                           // Extra room between the apps and the folders.
let menusReach: CGFloat = 900                          // How far from the left edge an app's menus may extend.
let prefs = UserDefaults.standard

// MARK: - Views

var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion } // Then things only fade.

extension CALayer {
    /// Fades from whatever is on screen now, so a change of mind halfway doesn't jump.
    func fade(to value: Float) {
        guard opacity != value else { return }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = presentation()?.opacity ?? opacity; a.toValue = value
        a.duration = 0.2; a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        CALayer.still { opacity = value }
        add(a, forKey: "fade")
    }
    /// What an animation shows at this moment, to go on from there when it is interrupted. Nil if it isn't running.
    func onScreen(_ key: String) -> CALayer? { animation(forKey: key) == nil ? nil : presentation() }
    /// Changes without Core Animation's own animations.
    static func still(_ change: () -> Void) { CATransaction.begin(); CATransaction.setDisableActions(true); change(); CATransaction.commit() }
    /// Sharp on every screen.
    static var pictureScale: CGFloat { NSScreen.screens.map(\.backingScaleFactor).max() ?? 2 }
    /// Replaces the picture, optionally with a cross-fade.
    func show(_ size: NSSize, crossFade: Bool, _ draw: ((NSRect) -> Void)?) {
        let scale = CALayer.pictureScale
        var picture: CGImage?
        if let draw, let b = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                              hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
            b.size = size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: b)
            draw(NSRect(origin: .zero, size: size))
            NSGraphicsContext.restoreGraphicsState()
            picture = b.cgImage
        }
        CALayer.still { contents = picture; contentsScale = scale }
        if crossFade { let t = CATransition(); t.type = .fade; t.duration = 0.2; add(t, forKey: "contents") }
    }
}

let iconType = NSPasteboard.PasteboardType("local.notchdock.icon")

final class SlotView: NSView, NSDraggingSource {
    var badge: String? { didSet { if badge != oldValue { drawBadge() } } }
    var dividerX: CGFloat? // Measured back from the tile.
    var hasDots = true { didSet { place() } } // Without dots the icon is centered.
    var isDropTarget = false { didSet { highlight.fade(to: isDropTarget ? 1 : 0) } }
    var dragId: String?, onDragStart: () -> Void = {}, onDragEnd: (NSPoint, Bool) -> Void = { _, _ in }
    private var pressedAt: NSPoint? { didSet { press(pressedAt != nil) } }
    var image: NSImage? { didSet { if image !== oldValue || icon.contentsScale != CALayer.pictureScale { drawIcon() } } }
    var opacity: Float = 1 { didSet { if isNew { CALayer.still { icon.opacity = opacity } } else { icon.fade(to: opacity) } } }
    var windows: Int? { didSet { if windows.map({ min(3, $0) }) != oldValue.map({ min(3, $0) }) { drawDots() } } } // nil: closed.
    var text: String?, isNew = true // New until first shown: starts in its final state.
    var tile = NSRect.zero { didSet { place() } } // The visible part; the rest of the view is clickable margin.
    private let highlight = CALayer(), icon = CALayer(), dots = CALayer(), badgeLayer = CALayer(), outline = CALayer(), fill = CALayer()
    private(set) var active = false
    var onHover: () -> Void = {}, onClick: (NSEvent.ModifierFlags) -> Void = { _ in }, onMenu: (SlotView) -> Void = { _ in }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        outline.borderWidth = 1; outline.cornerRadius = 7; outline.cornerCurve = .continuous; outline.opacity = 0
        fill.cornerRadius = 7; fill.cornerCurve = .continuous; fill.opacity = 0
        highlight.backgroundColor = NSColor.white.withAlphaComponent(0.25).cgColor; highlight.cornerRadius = 7; highlight.cornerCurve = .continuous; highlight.opacity = 0
        for l in [fill, highlight, icon, dots, badgeLayer, outline] { layer?.addSublayer(l) }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    func setName(_ name: String) { if toolTip != name { toolTip = name; setAccessibilityLabel(name) } }

    /// Fades the outline, and the softer fill behind the icon, in or out.
    func setActive(_ on: Bool) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            outline.borderColor = NSColor.controlAccentColor.cgColor
            fill.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.45).cgColor
        }
        guard on != active else { return }
        active = on
        for l in [outline, fill] { l.fade(to: on ? 1 : 0) }
    }
    private func place() {
        // Bottom to top: 2.5 margin, 3 dot, 2 gap, 20 icon artwork (24 with its own border), 2.5 margin.
        CALayer.still {
            outline.frame = tile.insetBy(dx: 1, dy: 0); highlight.frame = outline.frame; fill.frame = outline.frame
            icon.bounds.size = NSSize(width: iconSize, height: iconSize) // Not `frame`, which would be off while pressed.
            icon.position = NSPoint(x: tile.midX, y: hasDots ? tile.minY + 5.5 + iconSize / 2 : tile.midY)
            dots.frame = NSRect(x: tile.minX, y: tile.minY + 2, width: tile.width, height: 4)
            badgeLayer.frame = NSRect(x: tile.minX, y: tile.maxY - 12, width: tile.width, height: 12)
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { onHover() }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { showMenu() } else { pressedAt = event.locationInWindow }
    }
    override func mouseUp(with event: NSEvent) {
        if pressedAt != nil, bounds.contains(convert(event.locationInWindow, from: nil)) { onClick(event.modifierFlags) }
        pressedAt = nil
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start = pressedAt, let dragId, let image, hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 5 else { return }
        pressedAt = nil
        let pb = NSPasteboardItem()
        pb.setString(dragId, forType: iconType)
        let item = NSDraggingItem(pasteboardWriter: pb)
        item.setDraggingFrame(NSRect(x: tile.midX - 16, y: tile.midY - 16, width: 32, height: 32), contents: image)
        animator().alphaValue = 0.35
        onDragStart()
        beginDraggingSession(with: [item], event: event, source: self).animatesToStartingPositionsOnCancelOrFail = false
    }
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { c == .withinApplication ? .move : [] }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) { animator().alphaValue = 1; onDragEnd(p, operation != []) }

    /// Bounces while true. The hop in progress always finishes, so the icon lands instead of dropping.
    var isLaunching = false { didSet { if isLaunching && !oldValue { launchedAt = Date(); hop() } } }
    private var launchedAt = Date.distantPast, isHopping = false
    private func hop() {
        // Stops by itself if the app never reports back.
        guard isLaunching, !isHopping, !reduceMotion, window?.isVisible == true, Date().timeIntervalSince(launchedAt) < 15 else { return }
        isHopping = true
        let a = CAKeyframeAnimation(keyPath: "transform.translation.y")
        a.values = [0, 6, 0]; a.keyTimes = [0, 0.45, 1]; a.duration = 0.55
        a.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeIn)]
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in self?.isHopping = false; self?.hop() }
        icon.add(a, forKey: "hop")
        CATransaction.commit()
    }

    /// Slides in from `dx` points away. Additive, so slides that overlap in time join smoothly.
    func slide(from dx: CGFloat) {
        guard !reduceMotion else { return }
        let a = CABasicAnimation(keyPath: "position.x")
        a.fromValue = dx; a.toValue = 0; a.isAdditive = true
        a.duration = 0.25; a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer?.add(a, forKey: nil)
    }
    func appear(from dx: CGFloat) {
        let a = CABasicAnimation(keyPath: "opacity"); a.fromValue = 0; a.duration = 0.2
        layer?.add(a, forKey: "appear")
        if dx == 0 { grow(from: 0.5, to: 1) } else { slide(from: dx) }
    }
    func disappear(towards dx: CGFloat) {
        onClick = { _ in }; onMenu = { _ in }; dragId = nil
        if dx == 0 { grow(from: 1, to: 0.5) }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; animator().alphaValue = 0; if !reduceMotion { animator().frame.origin.x += dx } }, completionHandler: { self.removeFromSuperview() })
    }
    /// The icon gives way a little while the button is down.
    private func press(_ down: Bool) {
        let t = down && !reduceMotion ? CATransform3DMakeScale(0.9, 0.9, 1) : CATransform3DIdentity
        guard !CATransform3DEqualToTransform(icon.transform, t) else { return }
        CATransaction.begin(); CATransaction.setAnimationDuration(down ? 0.07 : 0.15); icon.transform = t; CATransaction.commit()
    }
    private func grow(from: CGFloat, to: CGFloat) {
        guard !reduceMotion else { return }
        let a = CABasicAnimation(keyPath: "transform.scale"); a.fromValue = from; a.toValue = to; a.duration = 0.2
        a.timingFunction = CAMediaTimingFunction(name: .easeOut); a.fillMode = .forwards; a.isRemovedOnCompletion = to == 1
        icon.add(a, forKey: "grow")
    }
    override func rightMouseDown(with event: NSEvent) { showMenu() }
    override func accessibilityPerformPress() -> Bool { onClick([]); return true }
    override func accessibilityPerformShowMenu() -> Bool { showMenu(); return true }
    func showMenu() { onMenu(self) }
    func popUp(_ menu: NSMenu) { menu.popUp(positioning: nil, at: NSPoint(x: tile.minX, y: -2), in: self) }

    private func drawIcon() {
        icon.show(NSSize(width: iconSize, height: iconSize), crossFade: false, image.map { image in { r in
            image.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        } })
    }
    private func drawDots() {
        dots.show(NSSize(width: slot, height: 4), crossFade: !isNew, windows.map { windows in { r in
            NSColor.white.withAlphaComponent(windows == 0 ? 0.6 : 1).setFill()
            if windows == 0 { // Running without windows: a dash, quieter than the dots.
                NSBezierPath(roundedRect: NSRect(x: r.midX - 4, y: 1, width: 8, height: 2), xRadius: 1, yRadius: 1).fill()
            }
            let n = min(3, windows), d: CGFloat = 3, gap: CGFloat = 2.5, total = CGFloat(n) * d + CGFloat(n - 1) * gap
            for i in 0..<n { NSBezierPath(ovalIn: NSRect(x: r.midX - total / 2 + CGFloat(i) * (d + gap), y: 0.5, width: d, height: d)).fill() }
        } })
    }
    private func drawBadge() {
        badgeLayer.show(NSSize(width: slot, height: 12), crossFade: !isNew, badge.map { badge in { b in
            let s = badge.count > 3 ? "•••" : badge
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 8, weight: .bold), .foregroundColor: NSColor.white]
            let size = s.size(withAttributes: a), w = max(11, size.width + 5), r = NSRect(x: b.maxX - w - 0.5, y: 0.5, width: w, height: 11)
            NSColor.systemRed.setFill()
            NSBezierPath(roundedRect: r, xRadius: 5.5, yRadius: 5.5).fill()
            s.draw(at: NSPoint(x: r.midX - size.width / 2, y: r.midY - size.height / 2), withAttributes: a)
        } })
    }

    /// Only what lies behind the icon; the rest are layers, so they can fade and move.
    override func draw(_ dirty: NSRect) {
        if let dividerX {
            NSColor.white.withAlphaComponent(0.25).setFill()
            NSRect(x: tile.minX - dividerX, y: tile.minY + 6, width: 1, height: tile.height - 12).fill()
        }
        if let text {
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white]
            let s = text.size(withAttributes: a)
            text.draw(at: NSPoint(x: tile.midX - s.width / 2, y: tile.midY - s.height / 2), withAttributes: a)
        }
    }
}

/// Receives icons and files dragged over a strip.
final class DropView: NSView {
    var onDrag: (NSDraggingInfo) -> NSDragOperation = { _ in [] }, onLeave: () -> Void = {}, onDrop: (NSDraggingInfo) -> Bool = { _ in false }
    override func draggingEntered(_ i: NSDraggingInfo) -> NSDragOperation { onDrag(i) }
    override func draggingUpdated(_ i: NSDraggingInfo) -> NSDragOperation { onDrag(i) }
    override func draggingExited(_ i: NSDraggingInfo?) { onLeave() }
    override func draggingEnded(_ i: NSDraggingInfo) { onLeave() }
    override func performDragOperation(_ i: NSDraggingInfo) -> Bool { onDrop(i) }
}

/// macOS doesn't deliver drops to windows in FixedLayer, so while something is being dragged an
/// invisible window in the normal layer sits exactly over each strip and catches it.
final class Catcher: NSPanel {
    let drop = DropView()
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        isOpaque = false; backgroundColor = .clear; hasShadow = false; hidesOnDeactivate = false
        animationBehavior = .none; isReleasedWhenClosed = false; ignoresMouseEvents = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        contentView = drop
        drop.registerForDraggedTypes([iconType, .fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
    }
    override var canBecomeKey: Bool { false }
    override func constrainFrameRect(_ r: NSRect, to s: NSScreen?) -> NSRect { r }
}

/// One frosted row of icons.
final class Strip: NSPanel {
    let catcher = Catcher()
    func catchDrags(_ on: Bool) {
        catching = on
        ignoresMouseEvents = on || isLeaving // Otherwise the strip itself would be found first.
        if on, isVisible { catcher.setFrame(frame, display: false); catcher.orderFrontRegardless() } else { catcher.orderOut(nil) }
    }
    private var catching = false, isLeaving = false, fades = 0
    /// Quieter, but still there.
    var isDimmed = false {
        didSet {
            guard isDimmed != oldValue, isVisible, !isLeaving else { return }
            NSAnimationContext.runAnimationGroup { $0.duration = isDimmed ? 0.4 : 0.15; animator().alphaValue = shownAlpha }
        }
    }
    private var shownAlpha: CGFloat { isDimmed ? dimmedAlpha : 1 }
    override func orderOut(_ sender: Any?) { catcher.orderOut(nil); super.orderOut(sender) } // Nothing can be dropped on icons that aren't there.
    /// Out of the way for the mouse at once, for the eye a moment later.
    func fadeOut() {
        guard isVisible, !isLeaving else { return }
        isLeaving = true; ignoresMouseEvents = true; fades += 1; catcher.orderOut(nil)
        let fade = fades // Another fade may have started by the time this one ends.
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.12; animator().alphaValue = 0 }, completionHandler: { if self.isLeaving && fade == self.fades { self.orderOut(nil); self.isLeaving = false } })
    }
    func fadeIn() {
        let appears = !isVisible || isLeaving
        isLeaving = false; ignoresMouseEvents = catching
        if !isVisible { alphaValue = 0 }
        orderFrontRegardless()
        if catching { catchDrags(true) } // Follows a strip that appeared or changed size meanwhile.
        FixedLayer.add(self)
        if appears { NSAnimationContext.runAnimationGroup { $0.duration = 0.15; animator().alphaValue = shownAlpha } }
    }
    private let marker = CALayer()
    var iconIds: [String] = [], stacks: [Stack] = [] // Left to right.
    var place = "" // Changes when the strip moves for a reason other than its icons.

    func stack(at x: CGFloat) -> Stack? {
        stacks.first { s in slots[s.id].map { $0.frame.minX <= x && x < $0.frame.maxX } ?? false }
    }
    func highlight(_ id: String?) { for (k, v) in slots { v.isDropTarget = k == id } }

    func slot(_ id: String) -> SlotView? { slots[id] }
    /// The icon to insert in front of (nil: after the last), and the icon under the pointer, if any.
    func target(at x: CGFloat, in ids: [String]) -> (before: String?, over: String?) {
        let v = ids.compactMap { id in slots[id].map { (id, $0.frame.minX + $0.tile.midX) } }
        return (v.first { x < $0.1 }?.0, ids.first { id in slots[id].map { $0.frame.minX <= x && x < $0.frame.maxX } ?? false })
    }
    /// Near the edge of a folder icon: between two icons rather than on one.
    func isBetweenStacks(_ x: CGFloat) -> Bool {
        guard let v = stack(at: x).flatMap({ slots[$0.id] }) else { return false }
        return abs(x - v.frame.minX - v.tile.midX) > 8
    }
    func showMarker(before id: String?, in ids: [String], _ on: Bool) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        marker.isHidden = !on
        if on {
            let v = (id ?? ids.last).flatMap { slots[$0] }
            let x = v.map { $0.frame.minX + (id == nil ? $0.tile.maxX : $0.tile.minX) } ?? stacks.first.flatMap { slots[$0.id] }.map { $0.frame.minX + $0.tile.minX - dividerGap } ?? frost.frame.midX
            marker.frame = NSRect(x: x - 1, y: graceBelow + 5, width: 2, height: 22)
            effectiveAppearance.performAsCurrentDrawingAppearance { marker.backgroundColor = NSColor.controlAccentColor.cgColor }
        }
        CATransaction.commit()
    }
    func clearDrag() { showMarker(before: nil, in: [], false); slots.values.forEach { $0.isDropTarget = false } }
    private let frost = Strip.makeFrost()
    private var slots: [String: SlotView] = [:]

    /// Icons keep their view between updates, so the outline can fade.
    func slotView(_ id: String) -> SlotView {
        if let v = slots[id] { return v }
        let v = SlotView()
        slots[id] = v
        contentView!.addSubview(v)
        return v
    }
    /// Where each icon is on screen, to slide it from there.
    var positions: [String: CGFloat] { slots.mapValues { frame.minX + $0.frame.minX + $0.tile.minX } }
    /// Icons `crossing` to or from the other strip slip under the notch, which lies towards `notch` (-1 left, 1 right).
    /// `moved` is how far the window itself just moved. Without animation everything is simply placed.
    func finish(keeping ids: Set<String>, frosted: NSRect, from old: [String: CGFloat], moved: CGFloat, animated: Bool, crossing: Set<String>, notch: CGFloat) {
        if animated && !reduceMotion && frost.frame != frosted {
            frost.setFrameOrigin(NSPoint(x: frost.frame.minX - moved, y: frost.frame.minY))
            NSAnimationContext.runAnimationGroup { $0.duration = 0.25; $0.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut); frost.animator().frame = frosted }
        } else { frost.frame = frosted }
        let now = positions
        for (id, v) in slots {
            if !ids.contains(id) {
                slots[id] = nil
                v.setFrameOrigin(NSPoint(x: v.frame.minX - moved, y: v.frame.minY))
                if animated { v.disappear(towards: crossing.contains(id) ? notch * v.tile.width : 0) } else { v.removeFromSuperview() }
            } else if animated, v.isNew { v.appear(from: crossing.contains(id) ? notch * v.tile.width : 0) }
            else if animated, let a = old[id], let b = now[id], abs(a - b) > 0.5 { v.slide(from: a - b) }
            v.isNew = false
        }
    }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        Strip.setUp(self)
        becomesKeyOnlyIfNeeded = true; allowsToolTipsWhenApplicationIsInactive = true
        ignoresMouseEvents = false // Set explicitly, so see-through parts catch the pointer too.
        contentView = NSView()
        contentView!.wantsLayer = true
        marker.cornerRadius = 1; marker.zPosition = 10; marker.isHidden = true
        contentView!.layer!.addSublayer(marker)
        contentView!.addSubview(frost)
    }
    /// What every window beside the notch has in common.
    static func setUp(_ w: NSPanel) {
        w.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false
        w.hidesOnDeactivate = false; w.animationBehavior = .none; w.isReleasedWhenClosed = false
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        w.appearance = NSAppearance(named: .vibrantDark)
    }
    static func makeFrost(corner: CGFloat = 9) -> NSVisualEffectView {
        let f = NSVisualEffectView()
        f.material = .hudWindow; f.blendingMode = .behindWindow; f.state = .active
        f.wantsLayer = true
        f.layer?.cornerRadius = corner; f.layer?.cornerCurve = .continuous; f.layer?.masksToBounds = true
        f.layer?.borderWidth = 0.5; f.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        return f
    }
    override var canBecomeKey: Bool { false }
    override func constrainFrameRect(_ r: NSRect, to s: NSScreen?) -> NSRect { r }
}
