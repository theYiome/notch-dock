import AppKit
import ServiceManagement

// MARK: - App

/// One icon: a running app, or a pinned app that is closed (`app` is nil).
struct Entry { var name: String, icon: NSImage?, url: URL?, app: NSRunningApplication? }

/// Where things are on one screen. Without a notch both notch edges are the middle of the screen.
struct Geometry {
    let screen: NSScreen, notchLeft: CGFloat, notchRight: CGFloat, barBottom: CGFloat, barHeight: CGFloat
    var hasNotch: Bool { notchLeft < notchRight }
    init(_ s: NSScreen) {
        screen = s
        if let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            (notchLeft, notchRight, barBottom, barHeight) = (l.maxX, r.minX, l.minY, l.height)
        } else {
            barHeight = max(24, s.frame.maxY - s.visibleFrame.maxY); barBottom = s.frame.maxY - barHeight
            notchLeft = s.frame.midX; notchRight = s.frame.midX
        }
    }
    /// Whether a point is in the menu bar.
    func inBar(_ p: NSPoint) -> Bool { p.y >= barBottom - graceBelow && screen.frame.insetBy(dx: 0, dy: -2).contains(p) }
}

/// The icons on one screen: on both sides of its notch, or all in the right strip if it has none.
final class Bar {
    let left = Strip(), right = Strip(), quiet = QuietBar()
    var strips: [Strip] { [left, right] }
    var geometry: Geometry
    var barLastSeen = Date.distantPast, menusInUse = false, isFullScreen = false, isDimmed = false, lastKey = ""
    init(_ g: Geometry) { geometry = g }
    func hide() { strips.forEach { $0.fadeOut() }; quiet.hide(); lastKey = "" }
    func close() { strips.forEach { $0.orderOut(nil) }; quiet.close() }
}

final class Controller: NSObject, NSApplicationDelegate {
    private var layout = Layout(), entries: [String: Entry] = [:], windowCounts: [pid_t: Int] = [:]
    private var bars: [CGDirectDisplayID: Bar] = [:]
    private var strips: [Strip] { bars.values.flatMap(\.strips) }
    private var probe: NSStatusItem!              // Invisible item: tells us where the menu bar icons begin.
    private var moveMonitor: Any?, dragMonitor: Any?, dragCount = NSPasteboard(name: .drag).changeCount, dragTimer: Timer?, pointerTimer: Timer?
    private var observation: NSKeyValueObservation?, timers: [Timer] = []
    private var settling: [Timer] = [], readingBadges = false
    private var closedIcons: [String: NSImage] = [:]

    func applicationDidFinishLaunching(_ n: Notification) {
        probe = NSStatusBar.system.statusItem(withLength: 1)
        probe.autosaveName = "NotchDockEdge"
        layout.others = prefs.stringArray(forKey: "order") ?? []

        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            nc.addObserver(self, selector: #selector(changed), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.bars.values.forEach { $0.lastKey = "" }; self?.render() // New accent color.
        }
        observation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in DispatchQueue.main.async { self?.changed() } }
        nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.timers.forEach { $0.invalidate() }; self?.timers = [] }
        Access.start()

        if !debug && !prefs.bool(forKey: "registeredLogin") {
            prefs.set(true, forKey: "registeredLogin")
            if SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
        }
        // While one of our menus is open, these monitors would take the pointer's moves away from it.
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { [weak self] _ in self?.menuIsUp = true; self?.watchPointer(false) }
        NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { [weak self] _ in self?.menuIsUp = false; self?.watchPointer(true); self?.pointerMoved() }
        watchPointer(true)
        changed()
    }

    private func watchPointer(_ on: Bool) {
        [moveMonitor, dragMonitor].forEach { if let m = $0 { NSEvent.removeMonitor(m) } }
        moveMonitor = nil; dragMonitor = nil
        guard on else { return }
        // Watching the pointer needs no permission. Clicks and keys are not observed.
        dragMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] _ in
            // The drag pasteboard changes only when something is really being dragged, not on selecting or resizing.
            guard let self, NSPasteboard(name: .drag).changeCount != self.dragCount else { return }
            self.catchDrags()
        }
        moveMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            if self?.pointerTimer == nil { self?.pointerMoved() } // Otherwise the timer is already checking.
        }
    }

    @objc private func changed() {
        startTimers()
        refresh()
        // Menus and spaces settle a moment after the notification.
        settling.forEach { $0.invalidate() }
        settling = [0.25, 1.0].map { t in Timer.scheduledTimer(withTimeInterval: t, repeats: false) { [weak self] _ in self?.refresh() } }
    }

    /// They stop while the screens sleep.
    private func startTimers() {
        guard timers.isEmpty else { return }
        // Slow safety net: apps can change their menus or type without any notification.
        // And macOS sends none when a window opens or closes, or when the default Dock changes.
        timers = [Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in self?.refresh() },
                  Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.poll() }]
        timers[0].tolerance = 1; timers[1].tolerance = 0.3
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
        layout.sync(pinned: pinnedIds, running: found.map(\.0).filter { !pinnedIds.contains($0) })
        stacks = (DockPins.readFolders() ?? stacks.filter { $0 != .trash }) + (showsTrash ? [.trash] : [])
        if layout != before { saveLayout() }
        windowCounts = countWindows()
        readBadges()
        render()
    }

    private func readBadges() {
        guard Access.allowed else { badges = [:]; return }
        guard !readingBadges else { return }
        readingBadges = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let now = Access.badges()
            DispatchQueue.main.async { self?.readingBadges = false; if let self, self.badges != now { self.badges = now; self.render() } }
        }
    }
    private func badge(_ e: Entry) -> String? { e.url.flatMap { badges[$0.standardizedFileURL.path] } }

    private func countWindows() -> [pid_t: Int] { Windows.counts(for: Set(entries.values.compactMap { $0.app?.processIdentifier })) }

    /// Every second: looks for what may have changed, and draws only if something did.
    private func poll() {
        let dockChanged = DockPins.read().map { $0 != pins } ?? false || DockPins.readFolders().map { $0 != stacks.filter { $0 != .trash } } ?? false
        if dockChanged { refresh(); return }
        let counts = countWindows(), trashFull = Files.trashIsFull
        if counts != windowCounts || trashFull != lastTrashFull { windowCounts = counts; lastTrashFull = trashFull; render() }
        else { bars.values.forEach(showQuiet) } // Keeps the time right.
    }

    private func saveLayout() {
        prefs.set(layout.others, forKey: "order")
    }
    private var stacks: [Stack] = [] // Folders, Recents and Trash, left to right.
    private var showsTrash: Bool {
        get { prefs.object(forKey: "showTrash") as? Bool ?? true }
        set { prefs.set(newValue, forKey: "showTrash") }
    }
    private var pins: [DockPins.Pin] = [], badges: [String: String] = [:]
    private var lastTrashFull = Files.trashIsFull, openStack: Stack?, panelRequest = 0
    private var springTarget: String?
    private var panel: FolderPanel? { didSet { dim() } }
    private var panelDisplay: CGDirectDisplayID = 0, menuIsUp = false
    private var dragging = false { didSet { dim() } }

    private func number(_ s: NSScreen) -> CGDirectDisplayID { s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0 }
    private func bar(_ s: NSScreen) -> Bar {
        if let b = bars[number(s)] { b.geometry = Geometry(s); return b }
        let b = Bar(Geometry(s))
        bars[number(s)] = b
        for strip in b.strips {
            strip.catcher.drop.onDrag = { [weak self, weak strip] info in strip.flatMap { self?.dragged(info, over: $0) } ?? [] }
            strip.catcher.drop.onLeave = { [weak self, weak strip] in strip?.clearDrag(); self?.springTarget = nil }
            strip.catcher.drop.onDrop = { [weak self, weak strip] info in strip.flatMap { self?.dropped(info, on: $0) } ?? false }
        }
        return b
    }

    /// Full screen can hide the menu bar, and our icons go with it.
    private func menuBarVisible(on s: NSScreen) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [], top = NSScreen.screens[0].frame.maxY - s.frame.maxY
        return list.contains { w in
            guard w[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.mainMenuWindow)),
                  let d = w[kCGWindowBounds as String] as? NSDictionary, let b = CGRect(dictionaryRepresentation: d) else { return false }
            return abs(b.width - s.frame.width) < 2 && abs(b.minY - top) < 5 && b.maxX > s.frame.minX && b.minX < s.frame.maxX // Not another display's bar. Any x: the bar slides sideways while switching desktops.
        }
    }

    // MARK: Making way for the menus

    /// Older versions of macOS ignore the setting. It is read from the global domain.
    private var menusHideThemselves: Bool { ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 && prefs.bool(forKey: "MenuBarShowMenuItemsOnHover") }

    /// Reaching for the menus (left of our icons) moves the icons in their way until the pointer leaves
    /// the menu bar and any open menu is closed. Pointing straight at the icons keeps them.
    private func pointerMoved() {
        guard !dragging else { return }
        let p = NSEvent.mouseLocation
        var changed = false, watch = false
        for bar in bars.values {
            let g = bar.geometry, screen = g.screen, strip = g.hasNotch ? bar.left : bar.right, before = bar.menusInUse, inBar = g.inBar(p)
            if bar.menusInUse {
                let end = g.hasNotch ? g.notchLeft : screen.frame.minX + menusReach
                bar.menusInUse = (inBar && p.x < end) || menuIsOpen(on: screen, leftOf: end)
            } else { bar.menusInUse = inBar && strip.isVisible && p.x < strip.frame.minX && strip.frame.minX < screen.frame.minX + menusReach }
            changed = changed || bar.menusInUse != before
            watch = watch || inBar || bar.menusInUse
        }
        if changed { render() }
        dim()
        // Mouse moves over our own icons or an open menu aren't reported, so check until the pointer has left.
        if watch {
            if pointerTimer == nil { pointerTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in self?.pointerMoved() } }
        } else { pointerTimer?.invalidate(); pointerTimer = nil }
    }

    /// In full screen the icons step back until the pointer comes to the top or something of ours is open.
    private func dim() {
        let p = NSEvent.mouseLocation
        for (id, bar) in bars {
            let dimmed = bar.isFullScreen && !bar.geometry.inBar(p) && !dragging && !menuIsUp && !(panel != nil && panelDisplay == id)
            guard dimmed != bar.isDimmed else { continue }
            bar.isDimmed = dimmed
            bar.strips.forEach { $0.isDimmed = dimmed }
            showQuiet(bar)
        }
    }

    /// Time, battery and the next desktops. macOS shows its own once the pointer is at the top.
    private func showQuiet(_ bar: Bar) {
        guard bar.isDimmed, !bar.lastKey.isEmpty else { bar.quiet.hide(); return }
        let g = bar.geometry
        let from = bar.left.isVisible ? bar.left.frame.minX + graceSide : g.hasNotch ? g.notchLeft - notchGap : bar.right.frame.minX + graceSide
        let to = bar.right.isVisible ? bar.right.frame.maxX - graceSide : g.notchRight + notchGap
        bar.quiet.show(besides: min(from, to)...to, y: g.barBottom, height: g.barHeight, on: g.screen, Desktops(on: number(g.screen), neighbours: true))
    }

    private func menuIsOpen(on s: NSScreen, leftOf x: CGFloat) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [], top = NSScreen.screens[0].frame.maxY - s.frame.maxY
        return list.contains { w in
            guard w[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.popUpMenuWindow)), w[kCGWindowOwnerPID as String] as? pid_t != getpid(),
                  let d = w[kCGWindowBounds as String] as? NSDictionary, let b = CGRect(dictionaryRepresentation: d) else { return false }
            return b.maxX > s.frame.minX && b.minX < x && b.maxY > top && b.minY < top + 60 // The window can start above the screen.
        }
    }

    // MARK: Drawing

    private func render() {
        let screens = NSScreen.screens, now = Set(screens.map(number))
        for (id, b) in bars where !now.contains(id) { b.close(); bars[id] = nil }
        for s in screens { bar(s).isFullScreen = Desktops(on: number(s), neighbours: false).isFullScreen }
        dim()
        for b in bars.values { render(b, b.geometry); showQuiet(b) }
    }

    private func render(_ bar: Bar, _ g: Geometry) {
        if menuBarVisible(on: g.screen) { bar.barLastSeen = Date() }
        else if Date().timeIntervalSince(bar.barLastSeen) < 0.6 { // Often just a transition: hide only if it stays away.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.render() }
            return
        } else { bar.hide(); return }

        // The status icons are equally far from the right edge on every screen.
        var status: CGFloat = 420
        if let w = probe.button?.window, let s = w.screen, w.frame.minX > Geometry(s).notchRight { status = s.frame.maxX - w.frame.minX }
        let end = g.screen.frame.maxX - status - 58 - edgeGap // Room for the system's access indicator, left of the icons.
        // macOS hides the menus until the pointer is at the top, so only the app's name needs room.
        // If that setting is off, or a macOS update removes it, leave room for menus of a usual length instead.
        let front = NSWorkspace.shared.frontmostApplication
        let name = ((front?.localizedName ?? "") as NSString).size(withAttributes: [.font: NSFont.boldSystemFont(ofSize: 13)]).width
        let start = g.screen.frame.minX + (menusHideThemselves ? 43 + name + 22 + edgeGap : 560)

        let ids = layout.all
        func room(_ from: CGFloat, _ to: CGFloat, _ stacks: [Stack]) -> Int { Int((to - from - 2 * pad - (stacks.isEmpty ? 0 : dividerGap)) / slot) - stacks.count }
        let from = g.hasNotch ? g.notchRight + notchGap : start
        let shown = room(from, end, stacks) > 0 ? stacks : [] // Apps come first if space is short.
        let plan = Plan(ids, leftSlots: g.hasNotch ? room(start, g.notchLeft - notchGap, []) : 0, rightSlots: room(from, end, shown))
        // "+N" goes where there is room for it.
        let moreOnLeft = g.hasNotch && room(from, end, shown) < 1 && !plan.left.isEmpty, leftMore = moreOnLeft ? plan.hidden : [], rightMore = moreOnLeft ? [] : plan.hidden

        let frontPid = front?.processIdentifier
        let key = "\(plan)|\(shown.map(\.id))\(Files.trashIsFull)|\(frontPid ?? 0)|\(bar.menusInUse)|\(g.screen.frame)\(g.notchLeft),\(g.barBottom)|\(g.hasNotch ? 0 : start)|" + ids.map { id in entries[id].map { "\($0.app?.processIdentifier ?? 0),\($0.app?.isHidden == true),\(windowCounts[$0.app?.processIdentifier ?? 0] ?? 0),\(badge($0) ?? ""),\($0.url?.path ?? "");" } ?? "" }.joined()
        guard key != bar.lastKey else { return }
        bar.lastKey = key
        let crossing = Set(bar.left.iconIds).intersection(plan.right).union(Set(bar.right.iconIds).intersection(plan.left))
        if g.hasNotch {
            // The margins of both sides meet in the middle of the notch (or one covers all of it), so the space between is ours too.
            let notch = g.notchRight - g.notchLeft + 2 * notchGap, alone = plan.left.isEmpty || plan.right.isEmpty && rightMore.isEmpty && shown.isEmpty
            fill(bar.left, plan.left.reversed(), leftMore, [], at: g.notchLeft - notchGap, outward: -1, inner: alone ? notch : notch / 2, g, frontPid, hidden: bar.menusInUse, crossing)
            fill(bar.right, plan.right, rightMore, shown, at: g.notchRight + notchGap, outward: 1, inner: alone ? notch : notch / 2, g, frontPid, hidden: false, crossing)
        } else {
            let count = plan.right.count + (plan.hidden.isEmpty ? 0 : 1)
            let width = CGFloat(count + shown.count) * slot + 2 * pad + (count > 0 && !shown.isEmpty ? dividerGap : 0)
            fill(bar.left, [], [], [], at: 0, outward: -1, inner: 0, g, frontPid, hidden: true, [])
            fill(bar.right, plan.right, plan.hidden, shown, at: max(start, min(g.screen.frame.midX - width / 2, end - width)).rounded(), outward: 1, inner: graceSide, g, frontPid, hidden: bar.menusInUse, crossing)
        }
        if debug { print("screen \(number(g.screen)) notch \(g.hasNotch) menusInUse \(bar.menusInUse) left \(plan.left) right \(plan.right) hidden \(plan.hidden) stacks \(shown.map(\.id)) frames \(bar.left.frame) \(bar.right.frame)"); fflush(stdout) }
    }

    /// Lays out one strip from `anchor` outward: margin, pad, icons, pad, margin. `ids` start nearest to the anchor.
    private func fill(_ strip: Strip, _ ids: [String], _ hidden: [String], _ stacks: [Stack], at anchor: CGFloat, outward: CGFloat, inner: CGFloat, _ g: Geometry, _ front: pid_t?, hidden isAway: Bool, _ crossing: Set<String>) {
        let apps = ids.count + (hidden.isEmpty ? 0 : 1), count = apps + stacks.count, gap = apps > 0 && !stacks.isEmpty ? dividerGap : 0
        guard count > 0 else { strip.iconIds = []; strip.orderOut(nil); return }
        let icons = CGFloat(count) * slot + gap, width = inner + pad + icons + pad + graceSide
        let height = graceBelow + g.barHeight + graceAbove, onLeft = outward < 0
        // Nothing to animate when the strip was hidden, or its screen changed.
        let place = "\(g.screen.frame)\(g.notchLeft)", old = strip.positions, oldX = strip.frame.minX, animated = strip.isVisible && strip.place == place
        strip.place = place
        strip.setFrame(NSRect(x: onLeft ? anchor + inner - width : anchor - inner, y: g.barBottom - graceBelow, width: width, height: height), display: false)
        /// Mirrors a span measured from the notch side into view coordinates.
        func mirror(_ from: CGFloat, _ w: CGFloat) -> CGFloat { onLeft ? width - from - w : from }
        /// Where slot `i` begins. The gap before the first folder belongs to that folder.
        func offset(_ i: Int) -> CGFloat { inner + pad + CGFloat(i) * slot + (i > apps ? gap : 0) }
        func slotView(_ i: Int, _ id: String, _ name: String) -> SlotView {
            let start = i == 0 ? 0 : offset(i)
            let end = i == count - 1 ? width : offset(i + 1)
            let f = NSRect(x: mirror(start, end - start), y: 0, width: end - start, height: height)
            let tileX = mirror(i == apps ? offset(i) + gap : offset(i), slot) - f.minX
            let v = strip.slotView(id)
            v.frame = f
            v.tile = NSRect(x: tileX, y: graceBelow + (g.barHeight - 30) / 2, width: slot, height: 30)
            v.setName(name)
            v.needsDisplay = true
            v.onHover = { [weak self] in self?.pointerMoved() }
            return v
        }
        let frosted = NSRect(x: mirror(inner, icons + 2 * pad), y: graceBelow, width: icons + 2 * pad, height: g.barHeight)
        for (i, id) in ids.enumerated() {
            guard let e = entries[id] else { continue }
            let v = slotView(i, id, e.name)
            v.image = e.icon
            v.windows = e.app.map { windowCounts[$0.processIdentifier] ?? 0 }
            v.setActive(e.app != nil && e.app?.processIdentifier == front)
            v.opacity = e.app == nil ? 0.6 : e.app!.isHidden ? 0.7 : 1
            v.badge = badge(e)
            let n = v.windows ?? 0
            v.setAccessibilityValue((e.app == nil ? "closed" : n == 1 ? "1 window" : "\(n) windows") + (v.badge.map { ", badge \($0)" } ?? ""))
            v.dragId = id
            v.onClick = { [weak self] in self?.clicked(e, $0) }
            v.onDragStart = { [weak self] in self?.catchDrags() }
            v.onDragEnd = { [weak self] in self?.dragEnded(id, at: $0, accepted: $1) }
            v.onMenu = { [weak self] v in self?.showMenu(id, e, from: v) }
        }
        if !hidden.isEmpty {
            let v = slotView(ids.count, "+", "\(hidden.count) more apps")
            v.text = "+\(hidden.count)"
            v.setActive(hidden.contains { id in entries[id]?.app.map { $0.processIdentifier == front } ?? false })
            v.onMenu = { [weak self] v in if let m = self?.overflowMenu(hidden) { v.popUp(m) } }
            v.onClick = { [weak v] _ in v?.showMenu() }
        }
        for (i, stack) in stacks.enumerated() {
            let v = slotView(apps + i, stack.id, stack.name)
            v.image = stack.icon
            v.hasDots = false
            // Halfway between the visible artwork: folders fill more of their width than the trash can or the clock.
            v.dividerX = i == 0 && apps > 0 ? (stack == .trash || stack == .recents ? 5 : 6) : nil
            v.dragId = stack == .trash ? nil : stack.id
            v.onDragStart = { [weak self] in self?.dismissPanel(); self?.catchDrags() }
            v.onDragEnd = { [weak self] in self?.dragEnded(stack.id, at: $0, accepted: $1) }
            v.onClick = { [weak self, weak v] flags in if let v { self?.clicked(stack, v, flags) } }
            v.onMenu = { [weak self] v in if let m = self?.menu(for: stack) { v.popUp(m) } }
        }
        strip.stacks = stacks
        strip.iconIds = onLeft ? ids.reversed() : ids
        strip.finish(keeping: Set(ids + (hidden.isEmpty ? [] : ["+"]) + stacks.map(\.id)), frosted: frosted, from: old, moved: strip.frame.minX - oldX, animated: animated, crossing: crossing, notch: -outward)
        if isAway { strip.fadeOut() } else { strip.fadeIn() }
    }

    // MARK: Dragging

    private func catchDrags() {
        dragCount = NSPasteboard(name: .drag).changeCount
        guard dragTimer == nil else { return }
        dragging = true
        for s in strips { s.catchDrags(true) }
        let t = Timer(timeInterval: 0.15, repeats: true) { [weak self] t in
            guard let self, NSEvent.pressedMouseButtons & 1 == 0 else { return }
            t.invalidate(); self.dragTimer = nil; self.dragging = false; self.springTarget = nil
            // Leave time for the drop itself to be delivered.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { if self.dragTimer == nil { for s in self.strips { s.catchDrags(false); s.clearDrag() } } }
        }
        RunLoop.main.add(t, forMode: .common) // Keeps running during the drag.
        dragTimer = t
    }

    /// Folders dropped between two folder icons are pinned there; dropped on one, they move into it.
    private func pinnable(_ files: [URL], _ strip: Strip, _ x: CGFloat) -> [Stack]? {
        guard !files.isEmpty, strip.isBetweenStacks(x), files.allSatisfy({ (try? $0.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])).map { $0.isDirectory == true && $0.isPackage != true } ?? false }) else { return nil }
        return files.map { .folder($0) }
    }
    /// The folder to insert in front of. Nothing goes after the Trash.
    private func folderTarget(_ strip: Strip, _ x: CGFloat) -> String? {
        strip.target(at: x, in: strip.stacks.map(\.id)).before ?? (strip.stacks.last == .trash ? Stack.trash.id : nil)
    }

    private func dragged(_ info: NSDraggingInfo, over strip: Strip) -> NSDragOperation {
        let x = info.draggingLocation.x, (before, over) = strip.target(at: x, in: strip.iconIds)
        let stack = strip.stack(at: x), stackIds = strip.stacks.map(\.id)
        if let id = info.draggingPasteboard.string(forType: iconType) {
            if stack == .trash, id.hasPrefix("@") || pins.contains(where: { $0.id == id }) { // As in the Dock: takes the icon off, nothing else.
                strip.showMarker(before: nil, in: [], false); strip.highlight(Stack.trash.id)
                return .move
            }
            strip.highlight(nil)
            if id.hasPrefix("@") { // Folders stay among folders.
                strip.showMarker(before: folderTarget(strip, x), in: stackIds, stack != nil)
                return stack == nil ? [] : .move
            }
            strip.showMarker(before: before, in: strip.iconIds, true)
            return .move
        }
        let files = droppedFiles(info)
        if let stack {
            springTarget = nil
            if pinnable(files, strip, x) != nil { strip.highlight(nil); strip.showMarker(before: folderTarget(strip, x), in: stackIds, true); return .link }
            strip.showMarker(before: nil, in: [], false)
            let op = operation(for: info, on: stack)
            strip.highlight(op == [] ? nil : stack.id)
            return op
        }
        if files.isEmpty { strip.clearDrag(); return [] }
        if files.allSatisfy({ $0.pathExtension == "app" }) { strip.highlight(nil); strip.showMarker(before: before, in: strip.iconIds, true); return .copy } // Pins it.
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

    private func operation(for info: NSDraggingInfo, on stack: Stack) -> NSDragOperation {
        let allowed = info.draggingSourceOperationMask, files = droppedFiles(info)
        switch stack {
        case .folder:
            if files.isEmpty { return promises(info).isEmpty ? [] : .copy }
            // Holding Option leaves only copy; without a move allowed, the original must stay.
            return allowed.contains(.move) ? .move : allowed.contains(.copy) ? .copy : []
        case .trash:
            if files.isEmpty { return [] }
            return allowed.contains(.move) ? .move : allowed.contains(.delete) ? .delete : [] // Never when only a copy was offered.
        case .file, .recents: return []
        }
    }

    private func dropped(_ info: NSDraggingInfo, on stack: Stack) -> Bool {
        let op = operation(for: info, on: stack), files = droppedFiles(info)
        if op == [] { return false }
        if files.isEmpty { return Files.receive(promises(info), in: stack.url) }
        Files.run { stack == .trash ? Files.discard(files) : Files.put(files, in: stack.url, copy: op == .copy) }
        return true
    }

    private func droppedFiles(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    private func dropped(_ info: NSDraggingInfo, on strip: Strip) -> Bool {
        let x = info.draggingLocation.x, (inside, over) = strip.target(at: x, in: strip.iconIds), stack = strip.stack(at: x)
        // The end of the left side is where the right side begins.
        let before = inside ?? bars.values.first { $0.left === strip }?.right.iconIds.first
        if let id = info.draggingPasteboard.string(forType: iconType) {
            if id.hasPrefix("@") {
                guard let stack, let dragged = stacks.first(where: { $0.id == id }) else { return false }
                if stack == .trash { DockPins.unpin(dragged); refresh() } else { pin([dragged], before: folderTarget(strip, x)) }
                return true
            }
            if stack == .trash, let pin = pins.first(where: { $0.id == id }) {
                DockPins.set(false, pin, name: "")
                refresh()
                return true
            }
            guard let e = entries[id] else { return false }
            apply(layout.dropping(id, before: before), e.url.map { [(DockPins.Pin(id: id, url: $0), e.name)] } ?? [])
            return true
        }
        let files = droppedFiles(info)
        if let stack {
            guard let new = pinnable(files, strip, x) else { return dropped(info, on: stack) }
            pin(new, before: folderTarget(strip, x))
            return true
        }
        if !files.isEmpty, files.allSatisfy({ $0.pathExtension == "app" }) {
            var new = layout, apps: [(pin: DockPins.Pin, name: String)] = []
            for url in files {
                guard let id = Bundle(url: url)?.bundleIdentifier, id != Layout.finder else { continue }
                new = new.dropping(id, before: before, pin: true)
                apps.append((DockPins.Pin(id: id, url: url), url.deletingPathExtension().lastPathComponent))
            }
            apply(new, apps)
            return true
        }
        guard let over, let url = entries[over]?.url, !files.isEmpty else { return false }
        NSWorkspace.shared.open(files, withApplicationAt: url, configuration: NSWorkspace.OpenConfiguration())
        return true
    }

    /// Pins folders in front of `target`, or moves them there.
    private func pin(_ new: [Stack], before target: String?) {
        var order = stacks.map(\.id)
        for s in new where s.id != target {
            order.removeAll { $0 == s.id }
            order.insert(s.id, at: target.flatMap(order.firstIndex) ?? order.firstIndex(of: Stack.trash.id) ?? order.count)
        }
        DockPins.pin(new, order: order) // All at once, because each change restarts the Dock.
        refresh()
    }

    /// `apps` are the ones that moved.
    private func apply(_ new: Layout, _ apps: [(pin: DockPins.Pin, name: String)]) {
        guard new != layout else { return }
        if new.pinned != layout.pinned {
            // Only real apps with their own identity can be pinned; Finder is always in the Dock anyway.
            let added = Set(new.pinned).subtracting(layout.pinned)
            guard added.allSatisfy({ id in id != Layout.finder && !id.contains("#") && apps.contains { $0.pin.id == id } }) else { return }
            DockPins.arrange(new.pinned, adding: apps.filter { added.contains($0.pin.id) })
        }
        layout = new
        saveLayout()
        refresh()
    }

    /// Like the Dock: dragging a pinned icon well away from the strip and letting go unpins it.
    private func dragEnded(_ id: String, at p: NSPoint, accepted: Bool) {
        strips.forEach { $0.clearDrag() }
        guard !accepted, NSEvent.pressedMouseButtons & 1 == 0, // Still held: cancelled with Escape.
              let screen = NSScreen.screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(p) }), p.y < Geometry(screen).barBottom - 80 else { return }
        if let s = stacks.first(where: { $0.id == id }) { DockPins.unpin(s); refresh(); return }
        guard let pin = pins.first(where: { $0.id == id }) else { return }
        DockPins.set(false, pin, name: "")
        refresh()
    }

    // MARK: Folders, Recents and Trash

    private func sortOrder(_ s: Stack) -> SortOrder { ((prefs.dictionary(forKey: "sort") as? [String: String])?[s.id]).flatMap(SortOrder.init) ?? .added }
    private func setSortOrder(_ s: Stack, _ o: SortOrder) {
        var all = prefs.dictionary(forKey: "sort") ?? [:]
        all[s.id] = o.rawValue
        prefs.set(all, forKey: "sort")
    }

    private func dismissPanel() { panelRequest += 1; panel?.dismiss() }
    private func clicked(_ stack: Stack, _ view: SlotView, _ flags: NSEvent.ModifierFlags) {
        let wasOpen = openStack == stack
        dismissPanel()
        switch stack {
        case .trash: NSWorkspace.shared.open(Files.trash)
        case .file(let url): NSWorkspace.shared.open(url)
        case .folder, .recents:
            if flags.contains(.command) { NSWorkspace.shared.open(stack.url) } else if !wasOpen { openPanel(stack, view) }
        }
    }
    private func openPanel(_ stack: Stack, _ view: SlotView) {
        dismissPanel()
        let request = panelRequest, order = sortOrder(stack)
        // In the background: macOS may first ask for access to the folder, and that must not freeze the dock.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let contents = FolderPanel.contents(stack, order)
            DispatchQueue.main.async {
                // Not if something else was clicked while it was loading.
                guard let self, request == self.panelRequest, let window = view.window, let screen = window.screen else { return }
                let p = FolderPanel(stack, order, contents: contents)
                p.onClose = { [weak self] in self?.panel = nil; self?.openStack = nil }
                p.onDragStart = { [weak self] in self?.catchDrags() }
                p.onTab = { [weak self, weak window] step in
                    guard let self, let strip = window as? Strip else { return }
                    let all = strip.stacks.filter { if case .folder = $0 { return true } else { return $0 == .recents } }
                    guard all.count > 1, let i = all.firstIndex(of: stack) else { return }
                    let next = all[(i + step + all.count) % all.count]
                    if let v = strip.slot(next.id) { self.openPanel(next, v) }
                }
                self.panelDisplay = self.number(screen); self.panel = p; self.openStack = stack
                p.show(under: window.convertToScreen(view.convert(view.tile, to: nil)), on: screen)
            }
        }
    }

    private func menu(for stack: Stack) -> NSMenu {
        dismissPanel()
        let m = NSMenu()
        m.autoenablesItems = false
        switch stack {
        case .folder, .recents:
            m.addItem(Item("Open in Finder") { NSWorkspace.shared.open(stack.url) })
            if stack != .recents { // Always newest first.
                let sub = NSMenu(), parent = NSMenuItem(title: "Sort By", action: nil, keyEquivalent: ""), now = sortOrder(stack)
                for o in SortOrder.allCases { sub.addItem(Item(o.rawValue, on: o == now) { [weak self] in self?.setSortOrder(stack, o) }) }
                parent.submenu = sub
                m.addItem(parent)
            }
        case .file(let url):
            m.addItem(Item("Open") { NSWorkspace.shared.open(url) })
            m.addItem(Item("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) })
        case .trash:
            m.addItem(Item("Open") { NSWorkspace.shared.open(Files.trash) })
            let empty = Item("Empty Trash…") { Files.emptyTrash() }
            empty.isEnabled = Files.trashIsFull
            m.addItem(empty)
        }
        m.addItem(.separator())
        if stack == .trash { m.addItem(Item("Hide Trash") { [weak self] in self?.showsTrash = false; self?.refresh() }) }
        else { m.addItem(Item("Remove from Dock") { [weak self] in DockPins.unpin(stack); self?.refresh() }) }
        addSettings(to: m)
        return m
    }

    private func addFolder() {
        NSApp.activate()
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = true; p.prompt = "Add"
        if p.runModal() == .OK { pin(p.urls.map { .folder($0) }, before: nil) }
    }

    /// Same modifiers as the Dock.
    private func clicked(_ e: Entry, _ flags: NSEvent.ModifierFlags) {
        dismissPanel()
        let previous = NSWorkspace.shared.frontmostApplication
        switch (flags.contains(.command), flags.contains(.option)) {
        case (true, false): if let url = e.url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        case (true, true): open(e) { [weak self] in self?.hideOthers(than: $0) }
        case (false, true): open(e) { if previous != $0 { previous?.hide() } }
        default:
            // A click on the app in use puts its window away. Not the second half of a double click that just opened it.
            if let app = e.app, app == previous, Date().timeIntervalSince(openedAt) > NSEvent.doubleClickInterval, Windows.areVisible(of: app.processIdentifier) { putAway(app) } else { open(e) }
        }
    }
    private var openedAt = Date.distantPast
    /// Minimizes the front window if we may, otherwise hides the app, which needs no permission. The next click brings it back.
    private func putAway(_ app: NSRunningApplication) {
        Access.queue.async { if !Windows.minimizeFront(of: app.processIdentifier) { DispatchQueue.main.async { app.hide() } } }
    }

    private func hideOthers(than app: NSRunningApplication?) {
        for other in NSWorkspace.shared.runningApplications where other.activationPolicy == .regular && other != app { other.hide() }
    }

    /// `then` runs only once the app is really there.
    private func open(_ e: Entry, then: @escaping (NSRunningApplication) -> Void = { _ in }) {
        openedAt = Date()
        let twins = NSWorkspace.shared.runningApplications.filter { $0.bundleURL != nil && $0.bundleURL == e.url }
        // Opening the bundle works like a Dock click: it also reopens a closed window.
        guard let url = e.url, twins.count <= 1 else { e.app?.unhide(); e.app?.activate(); if let app = e.app, !app.isTerminated { then(app) }; return }
        let c = NSWorkspace.OpenConfiguration()
        c.activates = true; c.addsToRecentItems = false
        let icons = e.app == nil ? entries.first { $0.value.url == e.url }.map { id, _ in strips.compactMap { $0.slot(id) } } ?? [] : []
        icons.forEach { $0.isLaunching = true }
        NSWorkspace.shared.openApplication(at: url, configuration: c) { app, error in
            DispatchQueue.main.async {
                icons.forEach { $0.isLaunching = false }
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

    /// Opens right on the press, so holding, dragging to an item and letting go works too.
    private func showMenu(_ id: String, _ e: Entry, from view: SlotView) {
        dismissPanel()
        view.popUp(menu(id, e))
    }

    private final class Answer { var recent: [URL] = [], access: (windows: [Access.Window], commands: [Access.Command]) = ([], []) }
    private func menu(_ id: String, _ e: Entry) -> NSMenu {
        let m = NSMenu()
        if e.app == nil { m.addItem(Item("Open") { [weak self] in self?.open(e) }) }
        // An app that hangs, or a slow disk, must not hold up the menu: after a moment it opens without their items.
        var windows: [Access.Window] = [], commands: [Access.Command] = [], recent: [URL] = []
        let asked = DispatchSemaphore(value: 0), answer = Answer(), pid = e.app?.processIdentifier
        DispatchQueue.global(qos: .userInteractive).async { answer.recent = RecentFiles.urls(for: id); if let pid { answer.access = Access.menuItems(of: pid) }; asked.signal() }
        if asked.wait(timeout: .now() + 0.3) == .success { recent = answer.recent; (windows, commands) = answer.access }
        if let app = e.app {
            for w in windows {
                let i = Item(w.title.count > 50 ? w.title.prefix(49) + "…" : w.title, on: w.isMain && !w.isMinimized) { app.unhide(); app.activate(); Access.queue.async { Access.show(w) } }
                if w.isMinimized { i.state = .mixed; i.mixedStateImage = NSImage(systemSymbolName: "diamond.fill", accessibilityDescription: "Minimized")?.withSymbolConfiguration(.init(pointSize: 7, weight: .regular)) } // As in the Dock.
                m.addItem(i)
            }
            if !windows.isEmpty { m.addItem(.separator()) }
            for c in commands { m.addItem(Item(c.title) { app.activate(); Access.queue.async { Access.run(c) } }) }
            if !commands.isEmpty { m.addItem(.separator()) }
        }
        if let url = e.url {
            addRecent(recent, to: m, url)
            m.addItem(Item("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) })
            let isPinned = pins.contains { $0.id == id }
            if isPinned || e.app?.bundleIdentifier == id, id != Layout.finder { // The Dock always shows Finder itself.
                m.addItem(Item("Keep in Dock", on: isPinned) { [weak self] in
                    DockPins.set(!isPinned, DockPins.Pin(id: id, url: url), name: e.name)
                    self?.refresh()
                })
            }
        }
        if let app = e.app {
            m.addItem(.separator())
            if (windowCounts[app.processIdentifier] ?? 0) > 0 { m.addItem(Item("Show All Windows") { Windows.showAll(of: app) }) }
            m.addItem(Item(app.isHidden ? "Show" : "Hide") { if app.isHidden { app.unhide() } else { app.hide() } })
            addAlternate(Item("Hide Others") { [weak self] in
                self?.open(e) { self?.hideOthers(than: $0) }
            }, to: m)
            if id != Layout.finder { // Finder always runs.
                m.addItem(Item("Quit") { app.terminate() })
                addAlternate(Item("Force Quit") { app.forceTerminate() }, to: m)
            }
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
        for s in [Stack.recents, .folder(Files.downloads)] {
            let isPinned = stacks.contains(s)
            sub.addItem(Item("Show \(s.name)", on: isPinned) { [weak self] in if isPinned { DockPins.unpin(s); self?.refresh() } else { self?.pin([s], before: nil) } })
        }
        sub.addItem(Item("Show Trash", on: showsTrash) { [weak self] in self?.showsTrash.toggle(); self?.refresh() })
        sub.addItem(Item("Add Folder…") { [weak self] in self?.addFolder() })
        sub.addItem(.separator())
        let login = SMAppService.mainApp.status == .enabled
        sub.addItem(Item("Open at Login", on: login) { if login { try? SMAppService.mainApp.unregister() } else { try? SMAppService.mainApp.register() } })
        if !Access.allowed {
            sub.addItem(Item("Allow Windows and Badges…") { _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary) })
        }
        sub.addItem(Item("Quit Notch Dock") { NSApp.terminate(nil) })
        let parent = NSMenuItem(title: "Notch Dock", action: nil, keyEquivalent: "")
        parent.submenu = sub
        m.addItem(.separator()); m.addItem(parent)
    }
}

if CommandLine.arguments.contains("--remove-login-item") { try? SMAppService.mainApp.unregister(); exit(0) } // For uninstall.sh.
if let id = Bundle.main.bundleIdentifier, NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0.processIdentifier != getpid() }) { exit(0) }
prefs.register(defaults: ["NSStatusItemSpacing": 2, "NSStatusItemSelectionPadding": 2])
let app = NSApplication.shared
let controller = Controller()
app.delegate = controller
app.setActivationPolicy(.accessory)
app.run()
