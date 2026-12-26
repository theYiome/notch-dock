import AppKit
import ServiceManagement

let debug = CommandLine.arguments.contains("--debug")
let slot: CGFloat = 28, iconSize: CGFloat = 24, notchGap: CGFloat = 4, edgeGap: CGFloat = 22
let pad: CGFloat = 4                                   // Frosted background beyond the outer icons.
let graceSide: CGFloat = 22, graceBelow: CGFloat = 3, graceAbove: CGFloat = 2 // Invisible clickable margin.
let dividerGap: CGFloat = 10                           // Extra room between the apps and Downloads/Trash.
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
    /// Changes without Core Animation's own animations.
    static func still(_ change: () -> Void) { CATransaction.begin(); CATransaction.setDisableActions(true); change(); CATransaction.commit() }
    /// Replaces the picture, optionally with a cross-fade.
    func show(_ size: NSSize, crossFade: Bool, _ draw: ((NSRect) -> Void)?) {
        let scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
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
    var image: NSImage? { didSet { drawIcon() } }
    var opacity: Float = 1 { didSet { if isNew { CALayer.still { icon.opacity = opacity } } else { icon.fade(to: opacity) } } }
    var windows: Int? { didSet { if windows.map({ min(3, $0) }) != oldValue.map({ min(3, $0) }) { drawDots() } } } // nil: closed.
    var text: String?, isNew = true // New until first shown: starts in its final state.
    var tile = NSRect.zero { didSet { place() } } // The visible part; the rest of the view is clickable margin.
    private let highlight = CALayer(), icon = CALayer(), dots = CALayer(), badgeLayer = CALayer(), outline = CALayer()
    private(set) var active = false
    var onHover: () -> Void = {}, onClick: (NSEvent.ModifierFlags) -> Void = { _ in }, onMenu: (SlotView) -> Void = { _ in }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        outline.borderWidth = 1; outline.cornerRadius = 7; outline.cornerCurve = .continuous; outline.opacity = 0
        highlight.backgroundColor = NSColor.white.withAlphaComponent(0.25).cgColor; highlight.cornerRadius = 7; highlight.cornerCurve = .continuous; highlight.opacity = 0
        for l in [highlight, icon, dots, badgeLayer, outline] { layer?.addSublayer(l) }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    func setName(_ name: String) { if toolTip != name { toolTip = name; setAccessibilityLabel(name) } }

    /// Fades the outline in or out.
    func setActive(_ on: Bool) {
        effectiveAppearance.performAsCurrentDrawingAppearance { outline.borderColor = NSColor.controlAccentColor.cgColor }
        guard on != active else { return }
        active = on
        outline.fade(to: on ? 1 : 0)
    }
    private func place() {
        // Bottom to top: 2.5 margin, 3 dot, 2 gap, 20 icon artwork (24 with its own border), 2.5 margin.
        CALayer.still {
            outline.frame = tile.insetBy(dx: 1, dy: 0); highlight.frame = outline.frame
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
    func appear() {
        let a = CABasicAnimation(keyPath: "opacity"); a.fromValue = 0; a.duration = 0.2
        layer?.add(a, forKey: "appear")
        grow(from: 0.5, to: 1)
    }
    func disappear() {
        onClick = { _ in }; onMenu = { _ in }; dragId = nil
        grow(from: 1, to: 0.5)
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; animator().alphaValue = 0 }, completionHandler: { self.removeFromSuperview() })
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
            NSColor.white.setFill()
            if windows == 0 { // Running without windows: a dash.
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

/// The two icons after the apps, like at the end of the Dock. Each can be hidden.
enum Extra: String, CaseIterable {
    case downloads = "@downloads", trash = "@trash"
    var name: String { self == .downloads ? "Downloads" : "Trash" }
    var isShown: Bool {
        get { prefs.object(forKey: "show" + name) as? Bool ?? true }
        nonmutating set { prefs.set(newValue, forKey: "show" + name) }
    }
    static var shown: [Extra] { allCases.filter(\.isShown) }
}

final class Strip: NSPanel {
    let catcher = Catcher()
    func catchDrags(_ on: Bool) {
        catching = on
        ignoresMouseEvents = on || isLeaving // Otherwise the strip itself would be found first.
        if on, isVisible { catcher.setFrame(frame, display: false); catcher.orderFrontRegardless() } else { catcher.orderOut(nil) }
    }
    private var catching = false, isLeaving = false, fades = 0
    /// Out of the way for the mouse at once, for the eye a moment later.
    func fadeOut() {
        guard isVisible, !isLeaving else { return }
        isLeaving = true; ignoresMouseEvents = true; fades += 1
        let fade = fades // Another fade may have started by the time this one ends.
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.12; animator().alphaValue = 0 }, completionHandler: { if self.isLeaving && fade == self.fades { self.orderOut(nil); self.isLeaving = false } })
    }
    func fadeIn() {
        isLeaving = false; ignoresMouseEvents = catching
        if !isVisible { alphaValue = 0 }
        orderFrontRegardless()
        if catching { catchDrags(true) } // Follows a strip that appeared or changed size meanwhile.
        FixedLayer.add(self)
        if alphaValue < 1 { NSAnimationContext.runAnimationGroup { $0.duration = 0.15; animator().alphaValue = 1 } }
    }
    private let marker = CALayer()
    var iconIds: [String] = [] // Left to right.
    var anchor: CGFloat = 0
    var extras: [Extra] = []

    func extra(at x: CGFloat) -> Extra? {
        extras.first { e in slots[e.rawValue].map { $0.frame.minX <= x && x < $0.frame.maxX } ?? false }
    }
    func highlight(_ id: String?) { for (k, v) in slots { v.isDropTarget = k == id } }

    func slot(_ id: String) -> SlotView? { slots[id] }
    /// The icon to insert in front of (nil: after the last), and the icon under the pointer.
    func target(at x: CGFloat) -> (before: String?, over: String?) {
        let v = iconIds.compactMap { id in slots[id].map { (id, $0.frame.minX + $0.tile.midX) } }
        return (v.first { x < $0.1 }?.0, v.min { abs($0.1 - x) < abs($1.1 - x) }?.0)
    }
    func showMarker(before id: String?, _ on: Bool) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        marker.isHidden = !on
        if on {
            let v = (id ?? iconIds.last).flatMap { slots[$0] }, x = v.map { $0.frame.minX + (id == nil ? $0.tile.maxX : $0.tile.minX) } ?? contentView!.bounds.midX
            marker.frame = NSRect(x: x - 1, y: graceBelow + 5, width: 2, height: 22)
            effectiveAppearance.performAsCurrentDrawingAppearance { marker.backgroundColor = NSColor.controlAccentColor.cgColor }
        }
        CATransaction.commit()
    }
    func clearDrag() { showMarker(before: nil, false); slots.values.forEach { $0.isDropTarget = false } }
    private let frost = NSVisualEffectView()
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
    /// `moved` is how far the window itself just moved. Without animation everything is simply placed.
    func finish(keeping ids: Set<String>, frosted: NSRect, from old: [String: CGFloat], moved: CGFloat, animated: Bool) {
        if animated && !reduceMotion && frost.frame != frosted {
            frost.setFrameOrigin(NSPoint(x: frost.frame.minX - moved, y: frost.frame.minY))
            NSAnimationContext.runAnimationGroup { $0.duration = 0.25; $0.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut); frost.animator().frame = frosted }
        } else { frost.frame = frosted }
        let now = positions
        for (id, v) in slots {
            if !ids.contains(id) {
                slots[id] = nil
                v.setFrameOrigin(NSPoint(x: v.frame.minX - moved, y: v.frame.minY))
                if animated { v.disappear() } else { v.removeFromSuperview() }
            } else if animated, v.isNew { v.appear() }
            else if animated, let a = old[id], let b = now[id], abs(a - b) > 0.5 { v.slide(from: a - b) }
            v.isNew = false
        }
    }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        isOpaque = false; backgroundColor = .clear; hasShadow = false
        hidesOnDeactivate = false; becomesKeyOnlyIfNeeded = true
        animationBehavior = .none; isReleasedWhenClosed = false; allowsToolTipsWhenApplicationIsInactive = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        ignoresMouseEvents = false // Set explicitly, so see-through parts catch the pointer too.
        appearance = NSAppearance(named: .vibrantDark)
        contentView = NSView()
        contentView!.wantsLayer = true
        marker.cornerRadius = 1; marker.zPosition = 10; marker.isHidden = true
        contentView!.layer!.addSublayer(marker)
        frost.material = .hudWindow; frost.blendingMode = .behindWindow; frost.state = .active
        frost.wantsLayer = true
        frost.layer?.cornerRadius = 9; frost.layer?.cornerCurve = .continuous; frost.layer?.masksToBounds = true
        frost.layer?.borderWidth = 0.5; frost.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        contentView!.addSubview(frost)
    }
    override var canBecomeKey: Bool { false }
    override func constrainFrameRect(_ r: NSRect, to s: NSScreen?) -> NSRect { r }
}

// MARK: - App

/// One icon: a running app, or a pinned app that is closed (`app` is nil).
struct Entry { var name: String, icon: NSImage?, url: URL?, app: NSRunningApplication? }

final class Controller: NSObject, NSApplicationDelegate {
    private var layout = Layout(), entries: [String: Entry] = [:], windowCounts: [pid_t: Int] = [:]
    private let leftStrip = Strip(), rightStrip = Strip()
    private var probe: NSStatusItem!              // Invisible item: tells us where the menu bar icons begin.
    private var barLastSeen = Date.distantPast, moveMonitor: Any?, dragMonitor: Any?, dragCount = NSPasteboard(name: .drag).changeCount, dragTimer: Timer?, pointerTimer: Timer?, menusInUse = false
    private var observation: NSKeyValueObservation?, timer: Timer?, dotsTimer: Timer?
    private var settling: [Timer] = [], readingBadges = false
    private var closedIcons: [String: NSImage] = [:]
    private var lastKey = ""

    func applicationDidFinishLaunching(_ n: Notification) {
        probe = NSStatusBar.system.statusItem(withLength: 1)
        probe.autosaveName = "NotchDockEdge"
        layout.outerLeft = prefs.stringArray(forKey: "lastLeft") ?? []
        layout.outerRight = prefs.stringArray(forKey: "lastRight") ?? []

        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification] {
            nc.addObserver(self, selector: #selector(changed), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.lastKey = ""; self?.render() // New accent color.
        }
        observation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in DispatchQueue.main.async { self?.changed() } }
        // Slow safety net: apps can change their menus or type without any notification.
        timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in self?.refresh() }
        timer?.tolerance = 1
        // macOS sends no notification when a window opens or closes.
        dotsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.countWindows() }
        dotsTimer?.tolerance = 0.3

        for strip in [leftStrip, rightStrip] {
            strip.catcher.drop.onDrag = { [weak self, unowned strip] in self?.dragged($0, over: strip) ?? [] }
            strip.catcher.drop.onLeave = { [weak self, unowned strip] in strip.clearDrag(); self?.springTarget = nil }
            strip.catcher.drop.onDrop = { [weak self, unowned strip] in self?.dropped($0, on: strip) ?? false }
        }
        if !debug && !prefs.bool(forKey: "registeredLogin") {
            prefs.set(true, forKey: "registeredLogin")
            if SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
        }
        // Watching the pointer needs no permission. Clicks and keys are not observed.
        dragMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] _ in
            // The drag pasteboard changes only when something is really being dragged, not on selecting or resizing.
            guard let self, NSPasteboard(name: .drag).changeCount != self.dragCount else { return }
            self.catchDrags()
        }
        moveMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            if self?.menusInUse == false { self?.pointerMoved() } // Otherwise the pointer timer is already checking.
        }
        changed()
    }

    @objc private func changed() {
        refresh()
        // Menus and spaces settle a moment after the notification.
        settling.forEach { $0.invalidate() }
        settling = [0.25, 1.0].map { t in Timer.scheduledTimer(withTimeInterval: t, repeats: false) { [weak self] _ in self?.refresh() } }
    }

    // MARK: State

    private func refresh() {
        var found: [(String, NSRunningApplication)] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !app.isTerminated {
            var id = app.bundleIdentifier ?? app.executableURL?.path ?? "pid-\(app.processIdentifier)"
            if found.contains(where: { $0.0 == id }) { id += "#\(app.processIdentifier)" }
            found.append((id, app))
        }
        found.sort { ($0.1.launchDate ?? .distantPast) < ($1.1.launchDate ?? .distantPast) }
        entries = [:]
        for (id, app) in found { entries[id] = Entry(name: app.localizedName ?? id, icon: app.icon, url: app.bundleURL, app: app) }
        pins = DockPins.read() ?? pins
        for pin in pins where entries[pin.id] == nil {
            // The app may have moved since it was pinned; skip it if it was deleted.
            let id = pin.id
            guard let url = FileManager.default.fileExists(atPath: pin.url.path) ? pin.url : NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { continue }
            let icon = closedIcons[url.path] ?? NSWorkspace.shared.icon(forFile: url.path)
            closedIcons[url.path] = icon
            entries[id] = Entry(name: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""), icon: icon, url: url, app: nil)
        }
        let before = layout
        let pinnedIds = pins.map(\.id).filter { entries[$0] != nil }
        layout.sync(pinned: pinnedIds, others: found.map(\.0).filter { !pinnedIds.contains($0) }, rightExtras: Extra.shown.count)
        if layout != before { saveLayout() }
        countWindows()
        readBadges()
        render()
    }

    private func readBadges() {
        guard DockMenu.available else { badges = [:]; return }
        guard !readingBadges else { return }
        readingBadges = true
        DockMenu.queue.async { [weak self] in
            let now = DockMenu.badges()
            DispatchQueue.main.async { self?.readingBadges = false; if let self, self.badges != now { self.badges = now; self.render() } }
        }
    }
    private func badge(_ e: Entry) -> String? { e.url.flatMap { badges[$0.standardizedFileURL.path] } }

    private func countWindows() {
        if Files.trashIsFull != lastTrashFull { lastTrashFull.toggle(); render() }
        if let now = DockPins.read(), now != pins { refresh(); return } // Changed in the default Dock.
        let counts = Windows.counts(for: Set(entries.values.compactMap { $0.app?.processIdentifier }))
        if counts != windowCounts { windowCounts = counts; render() }
    }

    private func saveLayout() {
        prefs.set(layout.outerLeft, forKey: "lastLeft"); prefs.set(layout.outerRight, forKey: "lastRight")
    }
    private var pins: [DockPins.Pin] = [], badges: [String: String] = [:]
    private var lastTrashFull = Files.trashIsFull, panel: FolderPanel?, panelRequest = 0
    private var springTarget: String?, dragging = false

    private struct Geometry { var screen: NSScreen, notchLeft: CGFloat, notchRight: CGFloat, barBottom: CGFloat, barHeight: CGFloat }
    private func geometry() -> Geometry? {
        if let s = NSScreen.screens.first(where: { $0.auxiliaryTopLeftArea != nil }), let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            return Geometry(screen: s, notchLeft: l.maxX, notchRight: r.minX, barBottom: l.minY, barHeight: l.height)
        }
        guard let s = NSScreen.screens.first else { return nil } // No notch (external display): meet in the middle.
        let h = max(24, s.frame.maxY - s.visibleFrame.maxY)
        return Geometry(screen: s, notchLeft: s.frame.midX, notchRight: s.frame.midX, barBottom: s.frame.maxY - h, barHeight: h)
    }

    /// False in full screen, where the menu bar is hidden.
    private func menuBarVisible(on s: NSScreen) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [], top = NSScreen.screens[0].frame.maxY - s.frame.maxY
        return list.contains { w in
            guard w[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.mainMenuWindow)),
                  let d = w[kCGWindowBounds as String] as? NSDictionary, let b = CGRect(dictionaryRepresentation: d) else { return false }
            return abs(b.width - s.frame.width) < 2 && abs(b.minY - top) < 5 && b.maxX > s.frame.minX && b.minX < s.frame.maxX // Not another display's bar. Any x: the bar slides sideways while switching desktops.
        }
    }

    // MARK: Making way for the menus

    private var menusHideThemselves: Bool { prefs.bool(forKey: "MenuBarShowMenuItemsOnHover") } // Read from the global domain.

    /// Reaching for the menus (left of our icons) moves the left icons away until the pointer leaves
    /// the menu bar and any open menu is closed. Pointing straight at the icons keeps them.
    private func pointerMoved() {
        guard !dragging, let g = geometry() else { return }
        let p = NSEvent.mouseLocation
        let inBar = p.y >= g.barBottom - graceBelow && g.screen.frame.insetBy(dx: 0, dy: -2).contains(p)
        let before = menusInUse
        if menusInUse { menusInUse = (inBar && p.x < g.notchLeft) || menuIsOpen(leftOf: g.notchLeft) }
        else { menusInUse = inBar && leftStrip.isVisible && p.x < leftStrip.frame.minX }
        if menusInUse != before { render() }
        // Mouse moves over our own icons or an open menu aren't reported, so check until the pointer has left.
        if inBar || menusInUse {
            if pointerTimer == nil { pointerTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in self?.pointerMoved() } }
        } else { pointerTimer?.invalidate(); pointerTimer = nil }
    }

    private func menuIsOpen(leftOf x: CGFloat) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { w in
            guard w[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.popUpMenuWindow)), w[kCGWindowOwnerPID as String] as? pid_t != getpid(),
                  let d = w[kCGWindowBounds as String] as? NSDictionary, let b = CGRect(dictionaryRepresentation: d) else { return false }
            return b.minX < x && b.minY < 60
        }
    }

    // MARK: Drawing

    private func render() {
        guard let g = geometry() else { return }
        if menuBarVisible(on: g.screen) { barLastSeen = Date() }
        else if Date().timeIntervalSince(barLastSeen) < 0.6 { // Often just a transition: hide only if it stays away.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.render() }
            return
        } else {
            leftStrip.orderOut(nil); rightStrip.orderOut(nil); lastKey = ""
            if debug { print("HIDDEN", Date().timeIntervalSince1970); fflush(stdout) }
            return
        }
        let probeX = probe.button?.window?.frame.minX ?? 0
        let iconsStart = probeX > g.notchRight ? probeX : g.screen.frame.maxX - 420
        let rightEnd = iconsStart - 58             // Room for the system's access indicator, left of the icons.
        // macOS hides the menus until the pointer is at the top, so only the app's name needs room.
        // If that setting is off, or a macOS update removes it, keep the left side short instead.
        let front = NSWorkspace.shared.frontmostApplication
        var leftSlots = 3
        if menusHideThemselves {
            let name = (front?.localizedName ?? "") as NSString
            let nameEnd = 43 + name.size(withAttributes: [.font: NSFont.boldSystemFont(ofSize: 13)]).width + 22
            leftSlots = Int((g.notchLeft - notchGap - edgeGap - 2 * pad - g.screen.frame.minX - nameEnd) / slot)
        }
        let rightSlots = Int((rightEnd - edgeGap - 2 * pad - g.notchRight - notchGap - (Extra.shown.isEmpty ? 0 : dividerGap)) / slot)
        let extras = rightSlots > Extra.shown.count ? Extra.shown : [] // Apps come first if space is short.
        let plan = Plan(layout, leftSlots: leftSlots, rightSlots: rightSlots - extras.count)
        let trashFull = Files.trashIsFull

        let frontPid = front?.processIdentifier
        let key = "\(plan)|\(extras)\(trashFull)|\(frontPid ?? 0)|\(menusInUse)|\(g.notchLeft),\(g.barBottom)|" + layout.all.map { id in entries[id].map { "\($0.app?.processIdentifier ?? 0),\($0.app?.isHidden == true),\(windowCounts[$0.app?.processIdentifier ?? 0] ?? 0),\(badge($0) ?? ""),\($0.url?.path ?? "");" } ?? "" }.joined()
        if key != lastKey {
            lastKey = key
            fill(leftStrip, plan.left, plan.leftHidden, anchor: g.notchLeft - notchGap, outward: -1, g, frontPid, alone: plan.right.isEmpty && plan.rightHidden.isEmpty && extras.isEmpty)
            fill(rightStrip, plan.right, plan.rightHidden, anchor: g.notchRight + notchGap, outward: 1, g, frontPid, alone: plan.left.isEmpty && plan.leftHidden.isEmpty, extras: extras)
            if debug { print("probe=\(probeX) menusInUse=\(menusInUse) slots=\(leftSlots)/\(rightSlots) left=\(plan.left)+\(plan.leftHidden) right=\(plan.right)+\(plan.rightHidden) frames=\(leftStrip.frame) \(rightStrip.frame)"); fflush(stdout) }
        }
    }

    private func fill(_ strip: Strip, _ ids: [String], _ hidden: [String], anchor: CGFloat, outward: CGFloat, _ g: Geometry, _ front: pid_t?, alone: Bool, extras: [Extra] = []) {
        let apps = ids.count + (hidden.isEmpty ? 0 : 1), count = apps + extras.count, gap = apps > 0 && !extras.isEmpty ? dividerGap : 0
        guard count > 0 else { strip.orderOut(nil); return }
        // Along the strip, from the notch outward: margin, pad, icons, pad, margin. The inner margins of both
        // sides meet in the middle of the notch (or one covers all of it), so the space between is ours too.
        let inner = (g.notchRight - g.notchLeft) / (alone ? 1 : 2) + notchGap, icons = CGFloat(count) * slot + gap, width = inner + pad + icons + pad + graceSide
        let height = graceBelow + g.barHeight + graceAbove, onLeft = outward < 0
        // Nothing to animate when the strip was hidden, or moved to another screen.
        let old = strip.positions, oldX = strip.frame.minX, animated = strip.isVisible && strip.anchor == anchor
        strip.anchor = anchor
        strip.setFrame(NSRect(x: onLeft ? anchor + inner - width : anchor - inner, y: g.barBottom - graceBelow, width: width, height: height), display: false)
        /// Mirrors a span measured from the notch side into view coordinates.
        func place(_ from: CGFloat, _ w: CGFloat) -> CGFloat { onLeft ? width - from - w : from }
        /// Where slot `i` begins. The gap before the first extra belongs to that extra.
        func offset(_ i: Int) -> CGFloat { inner + pad + CGFloat(i) * slot + (i > apps ? gap : 0) }
        func slotView(_ i: Int, _ id: String, _ name: String) -> SlotView {
            let start = i == 0 ? 0 : offset(i)
            let end = i == count - 1 ? width : offset(i + 1)
            let f = NSRect(x: place(start, end - start), y: 0, width: end - start, height: height)
            let tileX = place(i == apps ? offset(i) + gap : offset(i), slot) - f.minX
            let v = strip.slotView(id)
            v.frame = f
            v.tile = NSRect(x: tileX, y: graceBelow + (g.barHeight - 30) / 2, width: slot, height: 30)
            v.setName(name)
            v.needsDisplay = true
            return v
        }
        let frosted = NSRect(x: place(inner, icons + 2 * pad), y: graceBelow, width: icons + 2 * pad, height: g.barHeight)
        for (i, id) in ids.enumerated() {
            guard let e = entries[id] else { continue }
            let v = slotView(i, id, e.name)
            v.image = e.icon
            v.windows = e.app.map { windowCounts[$0.processIdentifier] ?? 0 }
            v.setActive(e.app != nil && e.app?.processIdentifier == front)
            v.opacity = e.app == nil ? 0.6 : e.app!.isHidden ? 0.7 : 1
            v.setAccessibilityValue(e.app == nil ? "closed" : "\(windowCounts[e.app!.processIdentifier] ?? 0) windows")
            v.badge = badge(e)
            v.dragId = id
            v.onClick = { [weak self] in self?.clicked(e, $0) }
            v.onDragStart = { [weak self] in self?.catchDrags() }
            v.onDragEnd = { [weak self] in self?.dragEnded(id, at: $0, accepted: $1) }
            v.onMenu = { [weak self] v in self?.showMenu(id, e, from: v) }
            v.onHover = { [weak self] in self?.pointerMoved() }
        }
        if !hidden.isEmpty {
            let v = slotView(ids.count, "+", "\(hidden.count) more apps")
            v.text = "+\(hidden.count)"
            v.setActive(hidden.contains { id in entries[id]?.app.map { $0.processIdentifier == front } ?? false })
            v.onMenu = { [weak self] v in if let m = self?.overflowMenu(hidden) { v.popUp(m) } }
            v.onClick = { [weak v] _ in v?.showMenu() }
            v.onHover = { [weak self] in self?.pointerMoved() }
        }
        for (i, extra) in extras.enumerated() {
            let v = slotView(apps + i, extra.rawValue, extra.name)
            v.image = extra == .downloads ? NSWorkspace.shared.icon(forFile: Files.downloads.path) : NSImage(named: Files.trashIsFull ? NSImage.trashFullName : NSImage.trashEmptyName)
            v.hasDots = false
            // Halfway between the visible artwork: the folder fills more of its width than the trash can.
            v.dividerX = i == 0 && apps > 0 ? (extra == .downloads ? 6 : 5) : nil
            v.onHover = { [weak self] in self?.pointerMoved() }
            v.onClick = { [weak self, weak v] flags in if let v { self?.clicked(extra, v, flags) } }
            v.onMenu = { [weak self] v in if let m = self?.menu(for: extra) { v.popUp(m) } }
        }
        strip.extras = extras
        strip.iconIds = onLeft ? ids.reversed() : ids
        strip.finish(keeping: Set(ids + (hidden.isEmpty ? [] : ["+"]) + extras.map(\.rawValue)), frosted: frosted, from: old, moved: strip.frame.minX - oldX, animated: animated)
        if strip === leftStrip && menusInUse { strip.fadeOut() } else { strip.fadeIn() }
        if debug, let dir = ProcessInfo.processInfo.environment["SNAP"], let c = strip.contentView {
            for ms in [100, 400] { DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms)) {
                guard let b = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(c.bounds.width) * 4, pixelsHigh: Int(c.bounds.height) * 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), let x = NSGraphicsContext(bitmapImageRep: b)?.cgContext else { return }
                x.scaleBy(x: 4, y: 4); (c.layer?.presentation() ?? c.layer)?.render(in: x)
                try? b.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + (onLeft ? "/left" : "/right") + "\(ms).png"))
            } }
        }
    }

    // MARK: Dragging

    private func catchDrags() {
        dragCount = NSPasteboard(name: .drag).changeCount
        guard dragTimer == nil else { return }
        dragging = true
        for s in [leftStrip, rightStrip] { s.catchDrags(true) }
        let t = Timer(timeInterval: 0.15, repeats: true) { [weak self] t in
            guard let self, NSEvent.pressedMouseButtons & 1 == 0 else { return }
            t.invalidate(); self.dragTimer = nil; self.dragging = false; self.springTarget = nil
            // Leave time for the drop itself to be delivered.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { if self.dragTimer == nil { for s in [self.leftStrip, self.rightStrip] { s.catchDrags(false); s.clearDrag() } } }
        }
        RunLoop.main.add(t, forMode: .common) // Keeps running during the drag.
        dragTimer = t
    }

    private func dragged(_ info: NSDraggingInfo, over strip: Strip) -> NSDragOperation {
        let x = info.draggingLocation.x, (before, over) = strip.target(at: x)
        let extra = strip.extra(at: x)
        if let id = info.draggingPasteboard.string(forType: iconType) {
            if extra == .trash, pins.contains(where: { $0.id == id }) { // As in the Dock: takes the icon off, not the app.
                strip.showMarker(before: nil, false); strip.highlight(extra!.rawValue)
                return .move
            }
            strip.highlight(nil)
            strip.showMarker(before: before, true)
            return .move
        }
        if let extra {
            springTarget = nil
            strip.showMarker(before: nil, false)
            let op = operation(for: info, on: extra)
            strip.highlight(op == [] ? nil : extra.rawValue)
            return op
        }
        let files = droppedFiles(info)
        if files.isEmpty { strip.clearDrag(); return [] }
        if files.allSatisfy({ $0.pathExtension == "app" }) { strip.highlight(nil); strip.showMarker(before: before, true); return .copy } // Pins it.
        strip.highlight(over)
        if springTarget != over { // Holding files over an icon brings that app forward, like the Dock.
            springTarget = over
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                guard let self, let over, self.springTarget == over, let e = self.entries[over], e.app != nil else { return }
                self.open(e)
            }
        }
        return over == nil ? [] : .copy
    }

    private func promises(_ info: NSDraggingInfo) -> [NSFilePromiseReceiver] { // Files that don't exist yet, e.g. images from a web page.
        info.draggingPasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? []
    }

    private func operation(for info: NSDraggingInfo, on extra: Extra) -> NSDragOperation {
        let allowed = info.draggingSourceOperationMask, files = droppedFiles(info)
        switch extra {
        case .downloads:
            if files.isEmpty { return promises(info).isEmpty ? [] : .copy }
            // Holding Option leaves only copy; without a move allowed, the original must stay.
            return allowed.contains(.move) ? .move : allowed.contains(.copy) ? .copy : []
        case .trash:
            if files.isEmpty { return [] }
            return allowed.contains(.move) ? .move : allowed.contains(.delete) ? .delete : [] // Never when only a copy was offered.
        }
    }

    private func dropped(_ info: NSDraggingInfo, on extra: Extra) -> Bool {
        let op = operation(for: info, on: extra), files = droppedFiles(info)
        if op == [] { return false }
        if extra == .downloads && files.isEmpty {
            return Files.receive(promises(info))
        }
        Files.run { extra == .trash ? Files.discard(files) : Files.put(files, in: Files.downloads, copy: op == .copy) }
        return true
    }

    private func droppedFiles(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    private func dropped(_ info: NSDraggingInfo, on strip: Strip) -> Bool {
        let (before, over) = strip.target(at: info.draggingLocation.x), onLeft = strip === leftStrip, extra = strip.extra(at: info.draggingLocation.x)
        if let id = info.draggingPasteboard.string(forType: iconType) {
            if extra == .trash, let pin = pins.first(where: { $0.id == id }) {
                DockPins.set(false, pin, name: "")
                refresh()
                return true
            }
            guard let e = entries[id] else { return false }
            apply(layout.dropping(id, before: before, onLeft: onLeft), id, e.url, e.name)
            return true
        }
        if let extra { return dropped(info, on: extra) }
        let files = droppedFiles(info)
        if !files.isEmpty, files.allSatisfy({ $0.pathExtension == "app" }) {
            for url in files {
                guard let id = Bundle(url: url)?.bundleIdentifier, id != "com.apple.finder" else { continue }
                apply(layout.dropping(id, before: before, onLeft: onLeft, pin: true), id, url, url.deletingPathExtension().lastPathComponent)
            }
            return true
        }
        guard let over, let url = entries[over]?.url, !files.isEmpty else { return false }
        NSWorkspace.shared.open(files, withApplicationAt: url, configuration: NSWorkspace.OpenConfiguration())
        return true
    }

    private func apply(_ new: Layout, _ id: String, _ url: URL?, _ name: String) {
        guard new != layout else { return }
        if new.pinned != layout.pinned {
            // Only real apps with their own identity can be pinned; Finder is always in the Dock anyway.
            let isNew = !layout.pinned.contains(id)
            if isNew && (id == "com.apple.finder" || id.contains("#") || url == nil) { return }
            DockPins.arrange(new.pinned, adding: isNew ? (DockPins.Pin(id: id, url: url!), name) : nil)
        }
        layout = new
        saveLayout()
        refresh()
    }

    /// Like the Dock: dragging a pinned icon well away from the strip and letting go unpins it.
    private func dragEnded(_ id: String, at p: NSPoint, accepted: Bool) {
        leftStrip.clearDrag(); rightStrip.clearDrag()
        guard !accepted, NSEvent.pressedMouseButtons & 1 == 0, // Still held: cancelled with Escape.
              let g = geometry(), p.y < g.barBottom - 80, let pin = pins.first(where: { $0.id == id }) else { return }
        DockPins.set(false, pin, name: "")
        refresh()
    }

    // MARK: Downloads and Trash

    private var sortOrder: SortOrder {
        get { prefs.string(forKey: "sortDownloads").flatMap(SortOrder.init) ?? .added }
        set { prefs.set(newValue.rawValue, forKey: "sortDownloads") }
    }

    private func dismissPanel() { panelRequest += 1; panel?.dismiss() }
    private func clicked(_ extra: Extra, _ view: SlotView, _ flags: NSEvent.ModifierFlags) {
        if extra == .trash { dismissPanel(); NSWorkspace.shared.open(Files.trash); return }
        if flags.contains(.command) { dismissPanel(); NSWorkspace.shared.open(Files.downloads); return }
        if panel != nil { dismissPanel(); return }
        panelRequest += 1
        let request = panelRequest, order = sortOrder
        // In the background: macOS may first ask for access to the folder, and that must not freeze the dock.
        DispatchQueue.global(qos: .userInitiated).async {
            let contents = Result { try FolderPanel.contents(Files.downloads, order) }
            DispatchQueue.main.async { [weak self] in
                // Not if something else was clicked while it was loading.
                guard let self, request == self.panelRequest, let window = view.window, let screen = self.geometry()?.screen else { return }
                let rect = window.convertToScreen(view.convert(view.tile, to: nil))
                let p = FolderPanel(folder: Files.downloads, contents: contents)
                p.onClose = { [weak self] in self?.panel = nil }
                p.onDragStart = { [weak self] in self?.catchDrags() }
                self.panel = p
                p.show(under: rect, on: screen)
            }
        }
    }

    private func menu(for extra: Extra) -> NSMenu {
        dismissPanel()
        let m = NSMenu()
        m.autoenablesItems = false
        if extra == .downloads {
            m.addItem(Item("Open in Finder") { NSWorkspace.shared.open(Files.downloads) })
            let sub = NSMenu(), parent = NSMenuItem(title: "Sort By", action: nil, keyEquivalent: "")
            for o in SortOrder.allCases { sub.addItem(Item(o.rawValue, on: o == sortOrder) { [weak self] in self?.sortOrder = o }) }
            parent.submenu = sub
            m.addItem(parent)
        } else {
            m.addItem(Item("Open") { NSWorkspace.shared.open(Files.trash) })
            let empty = Item("Empty Trash…") { Files.emptyTrash() }
            empty.isEnabled = Files.trashIsFull
            m.addItem(empty)
        }
        m.addItem(.separator())
        m.addItem(Item("Hide \(extra.name)") { [weak self] in extra.isShown = false; self?.refresh() })
        addSettings(to: m)
        return m
    }

    // MARK: Actions

    /// Same modifiers as the Dock.
    private func clicked(_ e: Entry, _ flags: NSEvent.ModifierFlags) {
        dismissPanel()
        let previous = NSWorkspace.shared.frontmostApplication
        switch (flags.contains(.command), flags.contains(.option)) {
        case (true, false): if let url = e.url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        case (true, true): open(e) { [weak self] in self?.hideOthers(than: $0) }
        case (false, true): open(e) { if previous != $0 { previous?.hide() } }
        default: open(e)
        }
    }

    private func hideOthers(than app: NSRunningApplication?) {
        for other in NSWorkspace.shared.runningApplications where other.activationPolicy == .regular && other != app { other.hide() }
    }

    /// `then` runs only once the app is really there.
    private func open(_ e: Entry, then: @escaping (NSRunningApplication) -> Void = { _ in }) {
        let twins = NSWorkspace.shared.runningApplications.filter { $0.bundleURL != nil && $0.bundleURL == e.url }
        // Opening the bundle works like a Dock click: it also reopens a closed window.
        guard let url = e.url, twins.count <= 1 else { e.app?.unhide(); e.app?.activate(); if let app = e.app, !app.isTerminated { then(app) }; return }
        let c = NSWorkspace.OpenConfiguration()
        c.activates = true; c.addsToRecentItems = false
        let icon = e.app == nil ? entries.first { $0.value.url == e.url }.flatMap { leftStrip.slot($0.key) ?? rightStrip.slot($0.key) } : nil
        icon?.isLaunching = true
        NSWorkspace.shared.openApplication(at: url, configuration: c) { app, error in
            DispatchQueue.main.async {
                icon?.isLaunching = false
                if let app = app ?? e.app, !app.isTerminated, error == nil || app.activate() { then(app) } else { NSSound.beep() }
            }
        }
    }

    private func overflowMenu(_ ids: [String]) -> NSMenu {
        let m = NSMenu()
        for id in ids {
            guard let e = entries[id] else { continue }
            let i = Item(e.app == nil ? "\(e.name) (closed)" : e.name) { [weak self] in self?.open(e) }
            if let icon = e.icon?.copy() as? NSImage { icon.size = NSSize(width: 18, height: 18); i.image = icon }
            m.addItem(i)
        }
        return m
    }

    /// The app's real Dock menu if we may read it, otherwise our own.
    private func showMenu(_ id: String, _ e: Entry, from view: SlotView) {
        dismissPanel()
        guard DockMenu.available, let url = e.url else { view.popUp(ownMenu(id, e)); return }
        DockMenu.queue.async { [weak self] in
            let start = Date()
            let items = DockMenu.read(url)
            if debug { print("MENU", id, items?.count ?? -1, "option-only:", (items ?? []).filter(\.alternate).map(\.title), "read ms", Int(Date().timeIntervalSince(start) * 1000)); fflush(stdout) }
            DispatchQueue.main.async {
                guard let self, view.window != nil else { if debug { print("MENU view gone"); fflush(stdout) }; return }
                view.popUp(items.map { self.mirroredMenu($0, id, e, url) } ?? self.ownMenu(id, e))
            }
        }
    }

    private func mirroredMenu(_ items: [DockMenu.Entry], _ id: String, _ e: Entry, _ url: URL) -> NSMenu {
        func build(_ items: [DockMenu.Entry]) -> NSMenu {
            let m = NSMenu()
            m.autoenablesItems = false
            for i in items {
                if i.title.isEmpty { m.addItem(.separator()); continue }
                let item = Item(i.title, on: i.checked) { DockMenu.queue.async { DockMenu.choose(i, in: url) } }
                item.isEnabled = i.enabled
                if i.alternate { item.isAlternate = true; item.keyEquivalentModifierMask = .option }
                if !i.children.isEmpty { item.submenu = build(i.children) }
                m.addItem(item)
            }
            return m
        }
        let m = build(items), recent = RecentFiles.urls(for: id)
        if !recent.contains(where: { u in items.contains { $0.title == u.lastPathComponent } }) { addRecent(recent, to: m, url) } // Some apps list them already.
        addSettings(to: m)
        return m
    }

    private func ownMenu(_ id: String, _ e: Entry) -> NSMenu {
        let m = NSMenu()
        if e.app == nil { m.addItem(Item("Open") { [weak self] in self?.open(e) }) }
        if let url = e.url {
            addRecent(RecentFiles.urls(for: id), to: m, url)
            m.addItem(Item("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) })
            let isPinned = pins.contains { $0.id == id }
            if isPinned || e.app?.bundleIdentifier == id, id != "com.apple.finder" { // The Dock always shows Finder itself.
                m.addItem(Item("Keep in Dock", on: isPinned) { [weak self] in
                    DockPins.set(!isPinned, DockPins.Pin(id: id, url: url), name: e.name)
                    self?.refresh()
                })
            }
        }
        if let app = e.app {
            m.addItem(.separator())
            m.addItem(Item(app.isHidden ? "Show" : "Hide") { if app.isHidden { app.unhide() } else { app.hide() } })
            addAlternate(Item("Hide Others") { [weak self] in
                self?.open(e) { self?.hideOthers(than: $0) }
            }, to: m)
            m.addItem(Item("Quit") { app.terminate() })
            addAlternate(Item("Force Quit") { app.forceTerminate() }, to: m)
        }
        addSettings(to: m)
        return m
    }

    /// Takes the previous item's place while Option is held.
    private func addAlternate(_ i: NSMenuItem, to m: NSMenu) { i.isAlternate = true; i.keyEquivalentModifierMask = .option; m.addItem(i) }

    private func addRecent(_ urls: [URL], to m: NSMenu, _ appURL: URL) {
        guard !urls.isEmpty else { return }
        let sub = NSMenu(), parent = NSMenuItem(title: "Recent Files", action: nil, keyEquivalent: "")
        for u in urls {
            let i = Item(u.lastPathComponent) { NSWorkspace.shared.open([u], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration()) }
            i.toolTip = u.path
            sub.addItem(i)
        }
        parent.submenu = sub
        m.addItem(parent)
    }

    private func addSettings(to m: NSMenu) {
        let sub = NSMenu()
        for extra in Extra.allCases {
            sub.addItem(Item("Show \(extra.name)", on: extra.isShown) { [weak self] in extra.isShown.toggle(); self?.refresh() })
        }
        sub.addItem(.separator())
        let login = SMAppService.mainApp.status == .enabled
        sub.addItem(Item("Open at Login", on: login) { if login { try? SMAppService.mainApp.unregister() } else { try? SMAppService.mainApp.register() } })
        if !DockMenu.available {
            sub.addItem(Item("Allow Full App Menus…") { _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary) })
        }
        sub.addItem(Item("Quit Notch Dock") { NSApp.terminate(nil) })
        let parent = NSMenuItem(title: "Notch Dock", action: nil, keyEquivalent: "")
        parent.submenu = sub
        m.addItem(.separator()); m.addItem(parent)
    }
}

if let id = Bundle.main.bundleIdentifier, NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0.processIdentifier != getpid() }) { exit(0) }
prefs.register(defaults: ["NSStatusItemSpacing": 2, "NSStatusItemSelectionPadding": 2])
let app = NSApplication.shared
let controller = Controller()
app.delegate = controller
app.setActivationPolicy(.accessory)
app.run()
