import AppKit

/// What other apps tell us through the Accessibility permission. Nothing here opens a menu or shows anything
/// on screen. (Reading an app's real Dock menu would: it has to be opened, and it appears where the Dock is.)
enum Access {
    static var allowed: Bool { AXIsProcessTrusted() }
    static let queue = DispatchQueue(label: "access", qos: .userInteractive)

    struct Window { var title: String, isMain: Bool, isMinimized: Bool, element: AXUIElement }
    struct Command { var title: String, element: AXUIElement }

    private static func value(_ e: AXUIElement, _ k: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v : nil
    }
    private static func children(_ e: AXUIElement) -> [AXUIElement] { value(e, "AXChildren") as? [AXUIElement] ?? [] }

    /// An app's windows on this desktop, and the "New…" commands from its File menu. Takes about 20 ms;
    /// an app that doesn't answer in time gives nothing, so the menu still opens.
    static func menuItems(of pid: pid_t) -> (windows: [Window], commands: [Command]) {
        guard allowed else { return ([], []) }
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.2) // For every element, not just this app's.
        let app = AXUIElementCreateApplication(pid)
        guard let all = value(app, "AXWindows") as? [AXUIElement] else { return ([], []) }
        let windows = all.compactMap { w -> Window? in
            guard value(w, "AXRole") as? String == "AXWindow", let title = value(w, "AXTitle") as? String, !title.isEmpty else { return nil }
            return Window(title: title, isMain: value(w, "AXMain") as? Bool ?? false, isMinimized: value(w, "AXMinimized") as? Bool ?? false, element: w)
        }
        // The menus are Apple, the app's own, then File (or Shell, …).
        guard let bar = value(app, "AXMenuBar"), case let menus = children(bar as! AXUIElement), menus.count > 2, let file = children(menus[2]).first else { return (windows, []) }
        let commands = children(file).prefix(12).compactMap { i -> Command? in
            guard let title = value(i, "AXTitle") as? String, title.hasPrefix("New "), value(i, "AXEnabled") as? Bool == true, children(i).isEmpty else { return nil }
            return Command(title: title, element: i)
        }
        return (windows, commands)
    }
    static func show(_ w: Window) {
        if w.isMinimized { AXUIElementSetAttributeValue(w.element, "AXMinimized" as CFString, kCFBooleanFalse) }
        AXUIElementPerformAction(w.element, "AXRaise" as CFString)
    }
    static func run(_ c: Command) { AXUIElementPerformAction(c.element, "AXPress" as CFString) }

    /// Unread badges shown on the default Dock's icons, by app path.
    static func badges() -> [String: String] {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier else { return [:] }
        let dock = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(dock, 0.5)
        guard let list = children(dock).first(where: { value($0, "AXRole") as? String == "AXList" }) else { return [:] }
        var found: [String: String] = [:]
        for tile in children(list) {
            if let label = value(tile, "AXStatusLabel") as? String, !label.isEmpty, let url = value(tile, "AXURL") as? URL { found[url.standardizedFileURL.path] = label }
        }
        return found
    }
}

/// Files recently opened in an app, from the list macOS keeps. Empty if there is none or it can't be read.
enum RecentFiles {
    static func urls(for bundleId: String, limit: Int = 10) -> [URL] {
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments/\(bundleId.lowercased()).sfl4")
        let types: [AnyClass] = [NSDictionary.self, NSArray.self, NSString.self, NSData.self, NSNumber.self, NSUUID.self, NSDate.self, NSURL.self]
        guard let data = try? Data(contentsOf: file), let root = try? NSKeyedUnarchiver.unarchivedObject(ofClasses: types, from: data) as? [String: Any],
              let items = root["items"] as? [[String: Any]] else { return [] }
        return items.prefix(limit).compactMap { item in
            var stale = false
            return (item["Bookmark"] as? Data).flatMap { try? URL(resolvingBookmarkData: $0, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale) }
        }
    }
}
