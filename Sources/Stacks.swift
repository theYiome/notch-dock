import AppKit
import QuickLookThumbnailing

/// File operations behind the Downloads and Trash icons. Nothing here ever overwrites or permanently deletes.
enum Files {
    static let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    static let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")

    /// "a.txt", then "a 2.txt", "a 3.txt"…
    static func freeName(for name: String, in folder: URL) -> URL {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var url = folder.appendingPathComponent(name), n = 2
        while (try? url.checkResourceIsReachable()) == true {
            url = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return url
    }

    /// Like Finder: moves on the same disk, copies otherwise or when asked to.
    static func put(_ files: [URL], in folder: URL, copy: Bool) -> [Error] {
        files.compactMap { file in
            if file.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL { return nil }
            let target = freeName(for: file.lastPathComponent, in: folder)
            func disk(_ u: URL) -> NSObject? { try? u.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject }
            do {
                if copy || disk(file) == nil || disk(file) != disk(folder) { try FileManager.default.copyItem(at: file, to: target) }
                else { try FileManager.default.moveItem(at: file, to: target) }
                return nil
            } catch { return error }
        }
    }

    /// Moves to the Trash, where everything can be put back. Disks are ejected instead, like in the Dock.
    static func discard(_ files: [URL]) -> [Error] {
        files.compactMap { file in
            do {
                if (try? file.resourceValues(forKeys: [.isVolumeKey]).isVolume) == true { try NSWorkspace.shared.unmountAndEjectDevice(at: file) }
                else { try FileManager.default.trashItem(at: file, resultingItemURL: nil) }
                return nil
            } catch { return error }
        }
    }

    /// The Trash itself can't be read without Full Disk Access, but the Dock notes whether it's full.
    static var trashIsFull: Bool { CFPreferencesCopyAppValue("trash-full" as CFString, "com.apple.dock" as CFString) as? Bool ?? false }

    /// Works in the background, one at a time, so a large copy can't freeze the dock.
    static func run(_ work: @escaping () -> [Error]) { queue.async { let errors = work(); DispatchQueue.main.async { report(errors) } } }
    private static let queue = DispatchQueue(label: "files", qos: .userInitiated)

    /// Receives files an app still has to write. Each gets a free name before its own turn ends.
    static func receive(_ promises: [NSFilePromiseReceiver]) -> Bool {
        guard let folder = try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: downloads, create: true) else { return false }
        for p in promises {
            p.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: receiving) { url, error in
                let errors = error.map { [$0] } ?? put([url], in: downloads, copy: false)
                guard !errors.isEmpty else { return }
                DispatchQueue.main.async {
                    report(errors)
                    if error == nil { NSWorkspace.shared.activateFileViewerSelecting([url]) } // It arrived but couldn't be moved: show where it is.
                }
            }
        }
        return true // The empty folder stays: more files may follow, and macOS clears temporary folders itself.
    }
    private static let receiving: OperationQueue = { let q = OperationQueue(); q.underlyingQueue = queue; return q }()

    private static func report(_ errors: [Error]) {
        guard let first = errors.first else { return }
        NSApp.activate()
        NSAlert(error: first).runModal()
    }

    static func emptyTrash() {
        NSApp.activate()
        let a = NSAlert()
        a.messageText = "Are you sure you want to permanently erase the items in the Trash?"
        a.informativeText = "You can't undo this action."
        a.alertStyle = .warning
        a.addButton(withTitle: "Cancel") // First, so that Return cancels.
        a.addButton(withTitle: "Empty Trash").hasDestructiveAction = true
        guard a.runModal() == .alertSecondButtonReturn else { return }
        let p = Process() // Finder does the work; macOS asks once whether we may control it.
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "tell application \"Finder\" to empty trash"]
        try? p.run()
    }
}

enum SortOrder: String, CaseIterable { case added = "Date Added", name = "Name", kind = "Kind" }

/// The panel under the Downloads icon. Files can be opened, dragged out, or right-clicked.
final class FolderPanel: NSPanel {
    var onClose: () -> Void = {}, onDragStart: () -> Void = {}
    private var monitors: [Any] = []
    static let limit = 100

    static func contents(_ folder: URL, _ order: SortOrder) throws -> [URL] {
        let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .localizedTypeDescriptionKey, .localizedNameKey]
        let all = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)
        let rows = all.map { ($0, try? $0.resourceValues(forKeys: Set(keys))) }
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

    init(folder: URL, contents: Result<[URL], Error>) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        isOpaque = false; backgroundColor = .clear; hasShadow = true; hidesOnDeactivate = false; isReleasedWhenClosed = false
        animationBehavior = .utilityWindow; appearance = NSAppearance(named: .vibrantDark)
        collectionBehavior = [.canJoinAllSpaces, .ignoresCycle, .fullScreenAuxiliary]

        var files: [URL] = [], problem: String?
        do { files = try contents.get() } catch { problem = "Notch Dock can't open this folder.\nAllow it in System Settings > Privacy & Security > Files & Folders." }
        if files.isEmpty && problem == nil { problem = "No items" }

        let cell = NSSize(width: 92, height: 92), columns = 5, footer: CGFloat = 34, inset: CGFloat = 8
        let shown = files.prefix(Self.limit), rows = (shown.count + columns - 1) / columns
        let width = CGFloat(columns) * cell.width + 2 * inset, gridHeight = problem == nil ? CGFloat(rows) * cell.height : 90
        let height = min(gridHeight, 4.5 * cell.height) + footer + inset
        setContentSize(NSSize(width: width, height: height))

        let frost = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        frost.material = .hudWindow; frost.blendingMode = .behindWindow; frost.state = .active; frost.wantsLayer = true
        frost.layer?.cornerRadius = 12; frost.layer?.cornerCurve = .continuous; frost.layer?.masksToBounds = true
        frost.layer?.borderWidth = 0.5; frost.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        contentView = frost

        if let problem {
            let l = NSTextField(wrappingLabelWithString: problem)
            l.alignment = .center; l.textColor = .secondaryLabelColor
            l.frame = NSRect(x: 20, y: footer + 10, width: width - 40, height: 60)
            frost.addSubview(l)
        } else {
            let scroll = NSScrollView(frame: NSRect(x: inset, y: footer, width: width - 2 * inset, height: height - footer - inset))
            scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.scrollerStyle = .overlay
            let grid = Grid(frame: NSRect(x: 0, y: 0, width: width - 2 * inset, height: gridHeight))
            for (i, url) in shown.enumerated() {
                let v = FileView(url, frame: NSRect(x: CGFloat(i % columns) * cell.width, y: CGFloat(i / columns) * cell.height, width: cell.width, height: cell.height))
                v.panel = self
                grid.addSubview(v)
            }
            scroll.documentView = grid
            frost.addSubview(scroll)
        }
        let more = files.count - shown.count
        let button = NSButton(title: more > 0 ? "\(more) More in Finder" : "Open in Finder", target: self, action: #selector(openFolder))
        button.bezelStyle = .accessoryBarAction; button.sizeToFit()
        button.setFrameOrigin(NSPoint(x: (width - button.frame.width) / 2, y: (footer - button.frame.height) / 2))
        frost.addSubview(button)
        self.folder = folder
    }
    private var folder: URL!
    private final class Grid: NSView { override var isFlipped: Bool { true } }
    override var canBecomeKey: Bool { true }
    @objc private func openFolder() { NSWorkspace.shared.open(folder); dismiss() }
    override func keyDown(with event: NSEvent) { if event.keyCode == 53 { dismiss() } else { super.keyDown(with: event) } } // Escape.

    func show(under rect: NSRect, on screen: NSScreen) {
        let x = min(max(rect.midX - frame.width / 2, screen.frame.minX + 8), screen.frame.maxX - frame.width - 8)
        setFrameOrigin(NSPoint(x: x, y: rect.minY - frame.height - 4))
        makeKeyAndOrderFront(nil)
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in self?.dismiss() }) { monitors.append(m) }
    }
    func dismiss() {
        monitors.forEach(NSEvent.removeMonitor); monitors = []
        guard isVisible else { return }
        orderOut(nil); onClose()
    }
}

final class FileView: NSView, NSDraggingSource {
    private let url: URL, icon = NSImageView(), label: NSTextField
    weak var panel: FolderPanel?
    private var pressedAt: NSPoint?

    init(_ url: URL, frame: NSRect) {
        self.url = url
        label = NSTextField(wrappingLabelWithString: FileManager.default.displayName(atPath: url.path))
        super.init(frame: frame)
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

    private func open() { NSWorkspace.shared.open(url); panel?.dismiss() }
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
    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu(), url = url
        m.addItem(Item("Open") { [weak self] in self?.open() })
        m.addItem(Item("Show in Finder") { [weak self] in NSWorkspace.shared.activateFileViewerSelecting([url]); self?.panel?.dismiss() })
        m.addItem(.separator())
        m.addItem(Item("Move to Trash") { [weak self] in self?.panel?.dismiss(); Files.run { Files.discard([url]) } })
        return m
    }
}
