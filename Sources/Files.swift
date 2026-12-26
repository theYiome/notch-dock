import AppKit

/// What sits after the apps, like at the end of the Dock.
enum Stack: Equatable {
    case folder(URL), file(URL), recents, trash

    /// Starts with "@", so it can't be mistaken for an app's.
    var id: String {
        switch self {
        case .folder(let u), .file(let u): return "@" + u.standardizedFileURL.path
        case .recents: return "@recents"
        case .trash: return "@trash"
        }
    }
    static func == (a: Stack, b: Stack) -> Bool { a.id == b.id }
    var url: URL {
        switch self {
        case .folder(let u), .file(let u): return u
        case .recents: return Self.recentsSearch
        case .trash: return Files.trash
        }
    }
    var name: String {
        switch self {
        case .folder(let u), .file(let u): return FileManager.default.displayName(atPath: u.path)
        case .recents: return "Recents"
        case .trash: return "Trash"
        }
    }
    var icon: NSImage? { self == .trash ? NSImage(named: Files.trashIsFull ? NSImage.trashFullName : NSImage.trashEmptyName) : NSWorkspace.shared.icon(forFile: url.path) }

    static let recentsSearch = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app/Contents/Resources/MyLibraries/myDocuments.cannedSearch")
    static let recentsQuery = #"(kMDItemLastUsedDate = "*") && ((kMDItemContentTypeTree = public.content) || (kMDItemContentTypeTree = "com.microsoft.*"cdw) || (kMDItemContentTypeTree = public.archive))"#
    /// Finder's own search for Recents, newest first. Spotlight answers it without any permission.
    static func recentFiles() -> [URL] {
        guard let q = MDQueryCreate(nil, recentsQuery as CFString, nil, nil) else { return [] }
        MDQuerySetSearchScope(q, [kMDQueryScopeHome] as CFArray, 0)
        guard MDQueryExecute(q, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        let library = NSHomeDirectory() + "/Library/"
        return (0..<MDQueryGetResultCount(q)).compactMap { i -> (Date, URL)? in
            let item = unsafeBitCast(MDQueryGetResultAtIndex(q, i), to: MDItem.self)
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String, let used = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date,
                  !path.hasPrefix(library), !path.contains("/.") else { return nil }
            return (used, URL(fileURLWithPath: path))
        }.sorted { $0.0 > $1.0 }.map(\.1)
    }
}

/// File operations behind the folder and Trash icons. Nothing here ever overwrites, and only Empty Trash deletes.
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
            let inside = folder.resolvingSymlinksInPath().path + "/", moved = file.resolvingSymlinksInPath().path + "/"
            if inside.hasPrefix(moved) { // Copying would go on until the disk is full.
                return CocoaError(.fileWriteInvalidFileName, userInfo: [NSLocalizedDescriptionKey: "“\(file.lastPathComponent)” can’t be put inside itself."])
            }
            let target = freeName(for: file.lastPathComponent, in: folder)
            func disk(_ u: URL) -> NSObject? { try? u.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject }
            do {
                if copy || disk(file) == nil || disk(file) != disk(folder) {
                    do { try FileManager.default.copyItem(at: file, to: target) }
                    catch {
                        // Half a copy is no use. A file someone else put there at the same moment stays.
                        if (error as? CocoaError)?.code != .fileWriteFileExists { try? FileManager.default.removeItem(at: target) }
                        throw error
                    }
                }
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
    static func receive(_ promises: [NSFilePromiseReceiver], in target: URL) -> Bool {
        guard let folder = try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true) else { return false }
        for p in promises {
            p.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: receiving) { url, error in
                let errors = error.map { [$0] } ?? put([url], in: target, copy: false)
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
