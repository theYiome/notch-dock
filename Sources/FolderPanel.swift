import AppKit
import QuickLookThumbnailing
import QuickLookUI

enum SortOrder: String, CaseIterable { case added = "Date Added", name = "Name", kind = "Kind" }

/// The panel that grows out of a folder icon. Files can be opened, dragged out or right-clicked, and folders
/// open in place. Keys: arrows, Space for a preview, Return, Escape, Tab for the next pinned folder, Command-Up or
/// Left on the first file to go back, Command-Delete for the Trash, or typing the start of a name.
final class FolderPanel: NSPanel {
    var onClose: () -> Void = {}, onDragStart: () -> Void = {}, onTab: (Int) -> Void = { _ in }
    static let limit = 100, columns = 5, cell = NSSize(width: 92, height: 92), header: CGFloat = 30, inset: CGFloat = 8

    private static let empty = "No items"
    private let root: Stack, order: SortOrder, frost = NSVisualEffectView()
    private var trail: [URL] = [], offsets: [NSPoint] = [], page = NSView(), grid = Grid(), backButton: NSButton?, views: [TileView] = [], selected: Int?
    private var monitors: [Any] = [], origin = NSPoint.zero, typed = "", typedAt = Date.distantPast, loads = 0, isLoading = false, isClosing = false

    /// May take a while: macOS can ask for access first. Call it in the background.
    static func contents(_ stack: Stack, _ order: SortOrder) -> Result<[URL], Error> {
        if stack == .recents { return .success(Stack.recentFiles()) }
        let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .localizedTypeDescriptionKey]
        return Result {
            let rows = try FileManager.default.contentsOfDirectory(at: stack.url, includingPropertiesForKeys: keys, options: .skipsHiddenFiles).map { ($0, try? $0.resourceValues(forKeys: Set(keys))) }
            func byName(_ a: URL, _ b: URL) -> Bool { a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending }
            return rows.sorted { a, b in
                switch order {
                case .added:
                    let x = a.1?.addedToDirectoryDate ?? .distantPast, y = b.1?.addedToDirectoryDate ?? .distantPast
                    return x == y ? byName(a.0, b.0) : x > y
                case .name: return byName(a.0, b.0)
                case .kind:
                    let x = a.1?.localizedTypeDescription ?? "", y = b.1?.localizedTypeDescription ?? ""
                    return x == y ? byName(a.0, b.0) : x < y
                }
            }.map(\.0)
        }
    }

    init(_ stack: Stack, _ order: SortOrder, contents: Result<[URL], Error>) {
        root = stack; self.order = order
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        isOpaque = false; backgroundColor = .clear; hidesOnDeactivate = false; isReleasedWhenClosed = false
        animationBehavior = .none; appearance = NSAppearance(named: .vibrantDark)
        collectionBehavior = [.canJoinAllSpaces, .ignoresCycle, .fullScreenAuxiliary]
        title = root.name // Never shown, but VoiceOver says it.
        page = makePage(contents)
        setContentSize(page.frame.size)
        frost.frame = page.frame; frost.autoresizingMask = [.width, .height]
        frost.material = .hudWindow; frost.blendingMode = .behindWindow; frost.state = .active; frost.wantsLayer = true
        frost.layer?.cornerRadius = 12; frost.layer?.cornerCurve = .continuous; frost.layer?.masksToBounds = true
        frost.layer?.borderWidth = 0.5; frost.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        let back = NSView(); back.wantsLayer = true
        contentView = back
        frost.frame = back.bounds
        back.addSubview(frost); frost.addSubview(page)
    }
    override var canBecomeKey: Bool { true }

    // MARK: Contents

    private func makePage(_ contents: Result<[URL], Error>) -> NSView {
        var files: [URL] = [], problem: String?
        do { files = try contents.get() }
        catch CocoaError.fileReadNoPermission { problem = "Notch Dock can't open this folder.\nAllow it in System Settings > Privacy & Security > Files & Folders." }
        catch { problem = error.localizedDescription }
        if files.isEmpty && problem == nil { problem = Self.empty }

        let cell = Self.cell, columns = Self.columns, inset = Self.inset, header = trail.isEmpty ? 0 : Self.header
        let shown = files.prefix(Self.limit), more = files.count - shown.count
        let top: CGFloat = problem == nil ? 0 : 60 // Room for the message above the only tile.
        let count = shown.count + 1, rows = (count + columns - 1) / columns
        let width = CGFloat(columns) * cell.width + 2 * inset, gridHeight = top + CGFloat(rows) * cell.height
        let height = min(gridHeight, 4.5 * cell.height) + header + 2 * inset
        let page = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        page.wantsLayer = true; page.autoresizingMask = .minYMargin // Stays at the top while the panel changes height.
        selected = nil
        grid = Grid(frame: NSRect(x: 0, y: 0, width: width - 2 * inset, height: gridHeight))
        views = shown.map { FileView($0) } + [FinderView(more: more)]
        for (i, v) in views.enumerated() {
            let column = problem == nil ? CGFloat(i % columns) : CGFloat(columns - 1) / 2 // Alone in the middle.
            v.setFrameOrigin(NSPoint(x: column * cell.width, y: top + CGFloat(i / columns) * cell.height))
            v.panel = self
            grid.addSubview(v)
        }
        if let problem {
            let l = NSTextField(wrappingLabelWithString: problem)
            l.alignment = .center; l.textColor = .secondaryLabelColor
            l.frame = NSRect(x: 12, y: problem == Self.empty ? 24 : 8, width: grid.frame.width - 24, height: 50)
            grid.addSubview(l)
        }
        let scroll = NSScrollView(frame: NSRect(x: inset, y: inset, width: width - 2 * inset, height: height - header - 2 * inset))
        scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.scrollerStyle = .overlay
        scroll.documentView = grid
        page.addSubview(scroll)
        backButton = nil
        if let folder = trail.last {
            let b = NSButton(image: NSImage(systemSymbolName: "chevron.backward.circle.fill", accessibilityDescription: "Back")!.withSymbolConfiguration(.init(pointSize: 17, weight: .medium))!, target: self, action: #selector(goBack))
            b.isBordered = false; b.toolTip = "Back (Left Arrow on the first item)"; b.contentTintColor = .secondaryLabelColor
            b.frame = NSRect(x: inset + 4, y: height - header - 2, width: 24, height: 24)
            let l = NSTextField(labelWithString: FileManager.default.displayName(atPath: folder.path))
            l.font = .systemFont(ofSize: 12, weight: .semibold); l.alignment = .center; l.lineBreakMode = .byTruncatingMiddle
            l.frame = NSRect(x: 44, y: height - header + 2, width: width - 88, height: 16)
            page.addSubview(b); page.addSubview(l)
            backButton = b
        }
        return page
    }
    /// The tiles, with one highlight that glides to the chosen tile.
    private final class Grid: NSView {
        override var isFlipped: Bool { true }
        private let highlight = CALayer()
        func highlight(_ frame: NSRect) {
            let isNew = highlight.superlayer == nil
            if isNew {
                wantsLayer = true
                highlight.cornerRadius = 8; highlight.cornerCurve = .continuous
                layer?.insertSublayer(highlight, at: 0)
            }
            CATransaction.begin(); CATransaction.setDisableActions(isNew || reduceMotion); CATransaction.setAnimationDuration(0.12)
            effectiveAppearance.performAsCurrentDrawingAppearance { highlight.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.45).cgColor }
            highlight.frame = frame
            CATransaction.commit()
        }
    }

    func open(_ url: URL) {
        guard !isLoading else { return }
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        if v?.isDirectory == true && v?.isPackage != true { trail.append(url); offsets.append(grid.visibleRect.origin); load(forward: true) }
        else { NSWorkspace.shared.open(url); dismiss() }
    }
    func openInFinder() { NSWorkspace.shared.open(trail.last ?? root.url); dismiss() }
    @objc private func goBack() { if !trail.isEmpty, !isLoading { let from = trail.removeLast(); load(forward: false, select: from, at: offsets.removeLast()) } }

    /// Shows the last folder of the trail. A folder grows out of its icon, and shrinks back into it.
    private func load(forward: Bool, select: URL? = nil, at offset: NSPoint? = nil) {
        loads += 1; isLoading = true
        let icon = forward ? views.first { $0.url == trail.last }.map(center) : nil
        let load = loads, stack = trail.last.map { Stack.folder($0) } ?? root, order = order, byKey = selected != nil
        DispatchQueue.global(qos: .userInitiated).async {
            let contents = Self.contents(stack, order)
            DispatchQueue.main.async { [self] in
                guard load == loads, !isClosing else { return }
                isLoading = false
                let old = page
                page = makePage(contents)
                let new = page, size = new.frame.size, home = select.flatMap { s in views.firstIndex { $0.url == s } }
                new.setFrameOrigin(NSPoint(x: 0, y: frost.bounds.height - size.height))
                frost.addSubview(new)
                if let offset { grid.scroll(offset) } // As it was left.
                if byKey { choose(home ?? 0, gliding: false) }
                // Both pages hang from the top, so their distance to it is what they share.
                let from = icon ?? home.map { center(views[$0]) } ?? NSPoint(x: size.width / 2, y: 0)
                zoom(forward ? new : old, about: from, out: !forward)
                fade(forward ? old : new, out: forward)
                NSAnimationContext.runAnimationGroup({
                    $0.duration = reduceMotion ? 0 : 0.25; $0.timingFunction = Self.easing
                    animator().setFrame(NSRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height), display: true)
                }, completionHandler: { self.invalidateShadow() })
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { old.removeFromSuperview() }
            }
        }
    }
    /// The middle of a tile's icon: x from the left and y down from the top of the page.
    private func center(_ v: TileView) -> NSPoint {
        guard let page = v.enclosingScrollView?.superview else { return .zero }
        let p = page.convert(NSPoint(x: v.icon.frame.midX, y: v.icon.frame.midY), from: v)
        return NSPoint(x: p.x, y: min(max(page.bounds.height - p.y, 0), page.bounds.height))
    }
    private static let easing = CAMediaTimingFunction(controlPoints: 0.3, 0.7, 0.2, 1)
    private func zoom(_ page: NSView, about p: NSPoint, out: Bool) {
        guard let layer = page.layer, !reduceMotion else { return fade(page, out: out) }
        let y = page.bounds.height - p.y
        let small = CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(p.x, y, 0), 0.1, 0.1, 1), -p.x, -y, 0)
        let a = CABasicAnimation(keyPath: "transform")
        a.fromValue = out ? layer.onScreen("zoom")?.transform ?? CATransform3DIdentity : small; a.toValue = out ? small : CATransform3DIdentity
        a.duration = 0.25; a.timingFunction = Self.easing
        a.fillMode = .forwards; a.isRemovedOnCompletion = !out
        layer.add(a, forKey: "zoom")
        fade(page, out: out)
    }
    private func fade(_ page: NSView, out: Bool) {
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = out ? page.layer?.onScreen("fade")?.opacity ?? 1 : 0; a.toValue = out ? 0 : 1; a.duration = 0.18
        a.fillMode = .forwards; a.isRemovedOnCompletion = !out
        page.layer?.add(a, forKey: "fade")
    }

    // MARK: Opening and closing

    func show(under icon: NSRect, on screen: NSScreen) {
        let x = min(max(icon.midX - frame.width / 2, screen.frame.minX + 8), screen.frame.maxX - frame.width - 8)
        setFrameOrigin(NSPoint(x: x, y: icon.minY - frame.height - 4))
        origin = NSPoint(x: icon.midX - frame.minX, y: icon.midY - frame.maxY) // From the top, which stays put when the height changes.
        hasShadow = false // Until it has its final shape.
        makeKeyAndOrderFront(nil); makeFirstResponder(nil)
        animate(opening: true) { [weak self] in if self?.isClosing == false { self?.hasShadow = true } }
        watchClicks()
        // While a file's menu is open, the monitor would take the clicks meant for it.
        NotificationCenter.default.addObserver(self, selector: #selector(ignoreClicks), name: NSMenu.didBeginTrackingNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(watchClicks), name: NSMenu.didEndTrackingNotification, object: nil)
    }
    /// A click outside closes the panel.
    @objc private func watchClicks() {
        guard !isClosing, monitors.isEmpty else { return }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in self?.dismiss() }) { monitors.append(m) }
    }
    @objc private func ignoreClicks() { monitors.forEach(NSEvent.removeMonitor); monitors = [] }
    func dismiss() {
        guard !isClosing else { return }
        isClosing = true
        ignoreClicks()
        if isPreviewing { QLPreviewPanel.shared().orderOut(nil) }
        hasShadow = false; ignoresMouseEvents = true
        onClose()
        animate(opening: false) { self.orderOut(nil) }
    }
    /// Grows out of the middle of the icon, or shrinks back into it.
    private func animate(opening: Bool, then: @escaping () -> Void) {
        guard let layer = frost.layer else { return then() }
        let origin = NSPoint(x: origin.x, y: frame.height + origin.y), now = layer.onScreen("open") // Closed while still opening.
        var small = CATransform3DMakeTranslation(origin.x, origin.y, 0)
        small = CATransform3DScale(small, 0.06, 0.06, 1)
        small = CATransform3DTranslate(small, -origin.x, -origin.y, 0)
        let grow = CABasicAnimation(keyPath: "transform"), fade = CABasicAnimation(keyPath: "opacity"), both = CAAnimationGroup()
        grow.fromValue = opening ? small : now?.transform ?? CATransform3DIdentity; grow.toValue = opening ? CATransform3DIdentity : small
        fade.fromValue = opening ? 0 : now?.opacity ?? 1; fade.toValue = opening ? 1 : 0
        both.animations = reduceMotion ? [fade] : [grow, fade]
        both.duration = opening ? 0.28 : 0.18
        both.timingFunction = opening ? CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1) : CAMediaTimingFunction(name: .easeIn)
        if !reduceMotion { fade.duration = both.duration * 0.35; fade.beginTime = opening ? 0 : both.duration * 0.65; fade.fillMode = .both } // See-through only while small.
        both.fillMode = .both; both.isRemovedOnCompletion = opening
        CATransaction.begin(); CATransaction.setCompletionBlock(then)
        layer.add(both, forKey: "open")
        CATransaction.commit()
    }

    // MARK: Keyboard

    private func choose(_ i: Int, gliding: Bool = true) {
        let i = min(max(i, 0), views.count - 1), v = views[i]
        selected = i
        grid.highlight(v.frame)
        NSAnimationContext.runAnimationGroup {
            $0.allowsImplicitAnimation = gliding && !reduceMotion; $0.duration = $0.allowsImplicitAnimation ? 0.12 : 0
            v.scrollToVisible(v.bounds.insetBy(dx: 0, dy: -8))
        }
        NSAccessibility.post(element: v, notification: .focusedUIElementChanged)
        backButton?.contentTintColor = i == 0 ? .controlAccentColor : .secondaryLabelColor // Lit while Left goes back.
        if isPreviewing { QLPreviewPanel.shared().reloadData() }
    }
    override var accessibilityFocusedUIElement: Any? { selected.map { views[$0] } ?? super.accessibilityFocusedUIElement }
    override func keyDown(with event: NSEvent) {
        guard !isClosing else { return }
        let command = event.modifierFlags.contains(.command), now = selected
        switch event.keyCode {
        case 53: dismiss() // Escape
        case 48: onTab(event.modifierFlags.contains(.shift) ? -1 : 1)
        case 49 where typed.isEmpty || Date().timeIntervalSince(typedAt) >= 1: choose(now ?? 0); togglePreview() // Space, unless it's part of a name.
        case 36, 76: if let now { views[now].open() } // Return, Enter
        case 51 where command: if let now { (views[now] as? FileView)?.trash() } // Delete
        case 126 where command: goBack()
        case 125 where command: if let now { views[now].open() }
        case 123 where now == 0 && !trail.isEmpty: if !event.isARepeat && !isPreviewing { goBack() } // Holding the key stops at the first file.
        case 123: choose((now ?? 1) - 1)
        case 124: choose((now ?? -1) + 1)
        case 126: if let now, now >= Self.columns { choose(now - Self.columns) } else { choose(now ?? 0) }
        case 125: if let now { if now / Self.columns < (views.count - 1) / Self.columns { choose(now + Self.columns) } } else { choose(0) }
        case 115: choose(0) // Home
        case 119: choose(views.count - 1) // End
        default:
            guard !command, let s = event.characters, s.rangeOfCharacter(from: .alphanumerics.union(.punctuationCharacters).union(.whitespaces)) != nil else { return super.keyDown(with: event) }
            typed = Date().timeIntervalSince(typedAt) < 1 ? typed + s : s
            typedAt = Date()
            if let i = views.firstIndex(where: { $0.url?.lastPathComponent.range(of: typed, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil }) { choose(i) }
        }
    }
    /// Command keys arrive here instead of in keyDown.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command), [51, 125, 126].contains(event.keyCode) else { return super.performKeyEquivalent(with: event) }
        keyDown(with: event)
        return true
    }
}

// MARK: - Quick Look

/// macOS finds us through the key window, and closes the preview itself on Space or Escape.
extension FolderPanel: QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    private var chosen: FileView? { selected.flatMap { views[$0] as? FileView } }
    private var isPreviewing: Bool { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible && QLPreviewPanel.shared().delegate === self }
    private func togglePreview() {
        guard chosen != nil, let p = QLPreviewPanel.shared() else { return }
        if isPreviewing { p.orderOut(nil) } else { p.makeKeyAndOrderFront(nil) }
    }
    func preview(_ v: FileView) { if let i = views.firstIndex(of: v) { choose(i); if !isPreviewing { togglePreview() } } }

    override func acceptsPreviewPanelControl(_ p: QLPreviewPanel!) -> Bool { !isClosing }
    override func beginPreviewPanelControl(_ p: QLPreviewPanel!) {
        p.dataSource = self; p.delegate = self
        p.level = NSWindow.Level(rawValue: level.rawValue + 1)
    }
    override func endPreviewPanelControl(_ p: QLPreviewPanel!) {
        p.dataSource = nil; p.delegate = nil
        if !isClosing { makeKey() } // Keys go on working here.
    }
    func numberOfPreviewItems(in p: QLPreviewPanel!) -> Int { chosen == nil ? 0 : 1 }
    func previewPanel(_ p: QLPreviewPanel!, previewItemAt i: Int) -> QLPreviewItem! { chosen.map { $0.url as NSURL } }
    /// The other keys work as if there were no preview, so arrows show the next file.
    func previewPanel(_ p: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown, [123, 124, 125, 126, 36, 76, 115, 119].contains(event.keyCode) else { return false }
        keyDown(with: event)
        return true
    }
    /// The preview zooms out of the file's icon, and back into it.
    func previewPanel(_ p: QLPreviewPanel!, sourceFrameOnScreenFor item: QLPreviewItem!) -> NSRect { chosen?.iconOnScreen ?? .zero }
    func previewPanel(_ p: QLPreviewPanel!, transitionImageFor item: QLPreviewItem!, contentRect: UnsafeMutablePointer<NSRect>!) -> Any! { chosen?.image }
}

// MARK: - Tiles

/// An icon with a name below it. It can be clicked, or chosen with the keyboard.
class TileView: NSView {
    let icon = NSImageView(), label: NSTextField
    var url: URL? { nil }
    weak var panel: FolderPanel?
    fileprivate var pressedAt: NSPoint? { didSet { icon.animator().alphaValue = pressedAt == nil ? 1 : 0.6 } }

    init(_ name: String) {
        label = NSTextField(wrappingLabelWithString: name)
        super.init(frame: NSRect(origin: .zero, size: FolderPanel.cell))
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.frame = NSRect(x: (frame.width - 48) / 2, y: 6, width: 48, height: 48)
        label.font = .systemFont(ofSize: 11); label.alignment = .center; label.textColor = .labelColor
        label.maximumNumberOfLines = 2; label.lineBreakMode = .byTruncatingMiddle; label.isSelectable = false
        label.cell?.truncatesLastVisibleLine = true
        label.frame = NSRect(x: 4, y: 57, width: frame.width - 8, height: 30)
        addSubview(icon); addSubview(label)
        setAccessibilityElement(true); setAccessibilityRole(.button); setAccessibilityLabel(name)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? { frame.contains(p) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    func open() {}
    override func accessibilityPerformPress() -> Bool { open(); return true }
    override func mouseDown(with e: NSEvent) { if e.clickCount == 1 { pressedAt = e.locationInWindow } } // A double click must not also open what appears under the pointer.
    override func mouseUp(with e: NSEvent) { if pressedAt != nil, bounds.contains(convert(e.locationInWindow, from: nil)) { open() }; pressedAt = nil }
}

/// The last tile: shows the folder in Finder, with all the files that didn't fit.
final class FinderView: TileView {
    init(more: Int) {
        super.init(more > 0 ? "\(more) More in Finder" : "Open in Finder")
        icon.image = NSImage(systemSymbolName: "arrowshape.turn.up.right.circle", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 40, weight: .light))
        icon.contentTintColor = .secondaryLabelColor
        label.lineBreakMode = .byWordWrapping
    }
    required init?(coder: NSCoder) { fatalError() }
    override func open() { panel?.openInFinder() }
}

final class FileView: TileView, NSDraggingSource {
    private let file: URL
    override var url: URL { file }

    init(_ url: URL) {
        file = url
        super.init(FileManager.default.displayName(atPath: url.path))
        icon.image = NSWorkspace.shared.icon(forFile: url.path)
        toolTip = url.lastPathComponent
        let r = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 48, height: 48), scale: 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: r) { [weak self] t, _ in
            if let t { DispatchQueue.main.async { self?.icon.image = t.nsImage } }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    var image: NSImage? { icon.image }
    var iconOnScreen: NSRect { window?.convertToScreen(convert(icon.frame, to: nil)) ?? .zero }
    override func open() { panel?.open(url) }
    override func mouseDragged(with e: NSEvent) {
        guard let s = pressedAt, hypot(e.locationInWindow.x - s.x, e.locationInWindow.y - s.y) > 4 else { return }
        pressedAt = nil
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(icon.frame, contents: icon.image)
        panel?.onDragStart()
        beginDraggingSession(with: [item], event: e, source: self)
    }
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { [.copy, .move, .link, .generic] }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) { if operation != [] { panel?.dismiss() } }
    func trash() { let url = url; panel?.dismiss(); Files.run { Files.discard([url]) } }
    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu(), url = url
        m.addItem(Item("Open") { [weak self] in self?.open() })
        m.addItem(Item("Quick Look") { [weak self] in if let self { self.panel?.preview(self) } })
        m.addItem(Item("Show in Finder") { [weak self] in NSWorkspace.shared.activateFileViewerSelecting([url]); self?.panel?.dismiss() })
        m.addItem(.separator())
        m.addItem(Item("Move to Trash") { [weak self] in self?.trash() })
        return m
    }
}
