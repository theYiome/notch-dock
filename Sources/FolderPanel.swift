import AppKit
import QuickLookThumbnailing
import QuickLookUI

enum SortOrder: String, CaseIterable { case added = "Date Added", name = "Name", kind = "Kind" }

/// The panel that grows out of a folder icon. Files can be opened, dragged out or right-clicked, and folders
/// open in place. Keys: arrows, Space for a preview, Return, Escape, Tab for the next pinned folder, Command-Up to go back,
/// Command-Delete for the Trash, or typing the start of a name.
final class FolderPanel: NSPanel {
    var onClose: () -> Void = {}, onDragStart: () -> Void = {}, onTab: (Int) -> Void = { _ in }
    static let limit = 100, columns = 5, cell = NSSize(width: 92, height: 92), footer: CGFloat = 34, inset: CGFloat = 8

    private let root: Stack, order: SortOrder, frost = NSVisualEffectView()
    private var trail: [URL] = [], page = NSView(), views: [FileView] = [], selected: Int?
    private var monitors: [Any] = [], origin = NSPoint.zero, typed = "", typedAt = Date.distantPast, loads = 0, isClosing = false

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
        do { files = try contents.get() } catch { problem = "Notch Dock can't open this folder.\nAllow it in System Settings > Privacy & Security > Files & Folders." }
        if files.isEmpty && problem == nil { problem = "No items" }

        let cell = Self.cell, columns = Self.columns, footer = Self.footer, inset = Self.inset
        let shown = files.prefix(Self.limit), rows = (shown.count + columns - 1) / columns
        let width = CGFloat(columns) * cell.width + 2 * inset, gridHeight = problem == nil ? CGFloat(rows) * cell.height : 90
        let height = min(gridHeight, 4.5 * cell.height) + footer + inset
        let page = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        page.wantsLayer = true; page.autoresizingMask = .minYMargin // Stays at the top while the panel changes height.
        views = []; selected = nil
        if let problem {
            let l = NSTextField(wrappingLabelWithString: problem)
            l.alignment = .center; l.textColor = .secondaryLabelColor
            l.frame = NSRect(x: 20, y: footer + 10, width: width - 40, height: 60)
            page.addSubview(l)
        } else {
            let scroll = NSScrollView(frame: NSRect(x: inset, y: footer, width: width - 2 * inset, height: height - footer - inset))
            scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.scrollerStyle = .overlay
            let grid = Grid(frame: NSRect(x: 0, y: 0, width: width - 2 * inset, height: gridHeight))
            for (i, url) in shown.enumerated() {
                let v = FileView(url, frame: NSRect(x: CGFloat(i % columns) * cell.width, y: CGFloat(i / columns) * cell.height, width: cell.width, height: cell.height))
                v.panel = self
                grid.addSubview(v); views.append(v)
            }
            scroll.documentView = grid
            page.addSubview(scroll)
        }
        let more = files.count - shown.count
        let button = NSButton(title: more > 0 ? "\(more) More in Finder" : "Open in Finder", target: self, action: #selector(openInFinder))
        button.bezelStyle = .accessoryBarAction; button.sizeToFit()
        button.setFrameOrigin(NSPoint(x: (width - button.frame.width) / 2, y: (footer - button.frame.height) / 2))
        page.addSubview(button)
        if !trail.isEmpty {
            let b = NSButton(title: "Back", image: NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)!, target: self, action: #selector(goBack))
            b.imagePosition = .imageLeading; b.bezelStyle = .accessoryBarAction; b.sizeToFit()
            b.setFrameOrigin(NSPoint(x: inset + 4, y: (footer - b.frame.height) / 2))
            page.addSubview(b)
        }
        return page
    }
    private final class Grid: NSView { override var isFlipped: Bool { true } }

    func open(_ url: URL) {
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        if v?.isDirectory == true && v?.isPackage != true { trail.append(url); load(forward: true) }
        else { NSWorkspace.shared.open(url); dismiss() }
    }
    @objc private func openInFinder() { NSWorkspace.shared.open(trail.last ?? root.url); dismiss() }
    @objc private func goBack() { if !trail.isEmpty { let from = trail.removeLast(); load(forward: false, select: from) } }

    /// Shows the last folder of the trail; the old page slides out as the new one slides in.
    private func load(forward: Bool, select: URL? = nil) {
        loads += 1
        let load = loads, stack = trail.last.map { Stack.folder($0) } ?? root, order = order, byKey = selected != nil || select != nil
        DispatchQueue.global(qos: .userInitiated).async {
            let contents = Self.contents(stack, order)
            DispatchQueue.main.async { [self] in
                guard load == loads, !isClosing else { return }
                let old = page
                page = makePage(contents)
                let new = page, size = new.frame.size, slide: CGFloat = reduceMotion ? 0 : forward ? 60 : -60
                new.setFrameOrigin(NSPoint(x: slide, y: frost.bounds.height - size.height)); new.alphaValue = 0
                frost.addSubview(new)
                if byKey, let i = select.flatMap({ s in views.firstIndex { $0.url == s } }) ?? (views.isEmpty ? nil : 0) { choose(i) }
                NSAnimationContext.runAnimationGroup({
                    $0.duration = 0.22; $0.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    animator().setFrame(NSRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height), display: true)
                    new.animator().alphaValue = 1; new.animator().frame.origin.x = 0
                    old.animator().alphaValue = 0; old.animator().frame.origin.x = -slide
                }, completionHandler: { old.removeFromSuperview(); self.invalidateShadow() })
            }
        }
    }

    // MARK: Opening and closing

    func show(under icon: NSRect, on screen: NSScreen) {
        let x = min(max(icon.midX - frame.width / 2, screen.frame.minX + 8), screen.frame.maxX - frame.width - 8)
        setFrameOrigin(NSPoint(x: x, y: icon.minY - frame.height - 4))
        origin = NSPoint(x: icon.midX - frame.minX, y: icon.midY - frame.minY)
        hasShadow = false // Until it has its final shape.
        makeKeyAndOrderFront(nil); makeFirstResponder(nil)
        animate(opening: true) { [weak self] in if self?.isClosing == false { self?.hasShadow = true } }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in self?.dismiss() }) { monitors.append(m) }
    }
    func dismiss() {
        guard !isClosing else { return }
        isClosing = true
        monitors.forEach(NSEvent.removeMonitor); monitors = []
        if isPreviewing { QLPreviewPanel.shared().orderOut(nil) }
        hasShadow = false; ignoresMouseEvents = true
        onClose()
        animate(opening: false) { self.orderOut(nil) }
    }
    /// Grows out of the middle of the icon, or shrinks back into it.
    private func animate(opening: Bool, then: @escaping () -> Void) {
        guard let layer = frost.layer else { return then() }
        var small = CATransform3DMakeTranslation(origin.x, origin.y, 0)
        small = CATransform3DScale(small, 0.06, 0.06, 1)
        small = CATransform3DTranslate(small, -origin.x, -origin.y, 0)
        let grow = CABasicAnimation(keyPath: "transform"), fade = CABasicAnimation(keyPath: "opacity"), both = CAAnimationGroup()
        grow.fromValue = opening ? small : CATransform3DIdentity; grow.toValue = opening ? CATransform3DIdentity : small
        fade.fromValue = opening ? 0 : 1; fade.toValue = opening ? 1 : 0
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

    private func choose(_ i: Int) {
        guard !views.isEmpty else { return }
        if let selected, selected < views.count { views[selected].isSelected = false }
        selected = min(max(i, 0), views.count - 1)
        views[selected!].isSelected = true
        if isPreviewing { QLPreviewPanel.shared().reloadData() }
    }
    override func keyDown(with event: NSEvent) {
        let command = event.modifierFlags.contains(.command), now = selected
        switch event.keyCode {
        case 53: dismiss() // Escape
        case 48: onTab(event.modifierFlags.contains(.shift) ? -1 : 1)
        case 49 where typed.isEmpty || Date().timeIntervalSince(typedAt) >= 1: choose(now ?? 0); togglePreview() // Space, unless it's part of a name.
        case 36, 76: if let now { views[now].open() } // Return, Enter
        case 51 where command: if let now { views[now].trash() } // Delete
        case 126 where command: goBack()
        case 125 where command: if let now { views[now].open() }
        case 123: choose((now ?? 1) - 1)
        case 124: choose((now ?? -1) + 1)
        case 126: if let now, now >= Self.columns { choose(now - Self.columns) } else { choose(now ?? 0) }
        case 125: choose(now.map { $0 + Self.columns } ?? 0)
        case 115: choose(0) // Home
        case 119: choose(views.count - 1) // End
        default:
            guard !command, let s = event.characters, s.rangeOfCharacter(from: .alphanumerics.union(.punctuationCharacters).union(.whitespaces)) != nil else { return super.keyDown(with: event) }
            typed = Date().timeIntervalSince(typedAt) < 1 ? typed + s : s
            typedAt = Date()
            if let i = views.firstIndex(where: { $0.url.lastPathComponent.range(of: typed, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil }) { choose(i) }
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
    private var chosen: FileView? { selected.flatMap { $0 < views.count ? views[$0] : nil } }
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

final class FileView: NSView, NSDraggingSource {
    let url: URL
    private let icon = NSImageView(), label: NSTextField
    weak var panel: FolderPanel?
    private var pressedAt: NSPoint?
    /// Chosen with the keyboard.
    var isSelected = false {
        didSet {
            effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = isSelected ? NSColor.controlAccentColor.withAlphaComponent(0.45).cgColor : nil }
            if isSelected { scrollToVisible(bounds.insetBy(dx: 0, dy: -8)); NSAccessibility.post(element: self, notification: .focusedUIElementChanged) }
        }
    }

    init(_ url: URL, frame: NSRect) {
        self.url = url
        label = NSTextField(wrappingLabelWithString: FileManager.default.displayName(atPath: url.path))
        super.init(frame: frame)
        wantsLayer = true; layer?.cornerRadius = 8; layer?.cornerCurve = .continuous
        icon.image = NSWorkspace.shared.icon(forFile: url.path)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.frame = NSRect(x: (frame.width - 48) / 2, y: 6, width: 48, height: 48)
        label.font = .systemFont(ofSize: 11); label.alignment = .center; label.textColor = .labelColor
        label.maximumNumberOfLines = 2; label.lineBreakMode = .byTruncatingMiddle; label.isSelectable = false
        label.cell?.truncatesLastVisibleLine = true
        label.frame = NSRect(x: 4, y: 57, width: frame.width - 8, height: 30)
        addSubview(icon); addSubview(label)
        toolTip = url.lastPathComponent
        setAccessibilityElement(true); setAccessibilityRole(.button); setAccessibilityLabel(url.lastPathComponent)
        let r = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 48, height: 48), scale: 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: r) { [weak self] t, _ in
            if let t { DispatchQueue.main.async { self?.icon.image = t.nsImage } }
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? { frame.contains(p) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var image: NSImage? { icon.image }
    var iconOnScreen: NSRect { window?.convertToScreen(convert(icon.frame, to: nil)) ?? .zero }
    func open() { panel?.open(url) }
    override func accessibilityPerformPress() -> Bool { open(); return true }
    override func mouseDown(with e: NSEvent) { pressedAt = e.locationInWindow }
    override func mouseUp(with e: NSEvent) { if pressedAt != nil, bounds.contains(convert(e.locationInWindow, from: nil)) { open() }; pressedAt = nil }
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
