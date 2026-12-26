import AppKit

/// Reads an app's real menu from the default Dock. Needs System & App Protection Override; without it,
/// callers use our own menu. Only the Dock is ever read, never other apps.
enum DockMenu {
    struct Entry { var title: String, enabled: Bool, checked: Bool, alternate: Bool, path: [Int], titles: [String], children: [Entry] }
    static var available: Bool { AXIsProcessTrusted() }
    static let queue = DispatchQueue(label: "dockmenu", qos: .userInteractive)

    private static func value(_ e: AXUIElement, _ k: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v : nil
    }
    private static func children(_ e: AXUIElement) -> [AXUIElement] { value(e, "AXChildren") as? [AXUIElement] ?? [] }

    private static func open(_ url: URL) -> AXUIElement? {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier else { return nil }
        let dock = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(dock, 0.5)
        guard let list = children(dock).first(where: { value($0, "AXRole") as? String == "AXList" }),
              let tile = children(list).first(where: { (value($0, "AXURL") as? URL)?.standardizedFileURL.path == url.standardizedFileURL.path }) else { return nil }
        AXUIElementPerformAction(tile, "AXShowMenu" as CFString)
        let end = Date().addingTimeInterval(0.6)
        while Date() < end {
            if let m = children(tile).first(where: { value($0, "AXRole") as? String == "AXMenu" }) { return m }
            usleep(8000)
        }
        return nil
    }
    private static func read(_ menu: AXUIElement, _ path: [Int], _ titles: [String]) -> [Entry] {
        children(menu).enumerated().map { i, item in
            let title = value(item, "AXTitle") as? String ?? "", p = path + [i], t = titles + [title]
            return Entry(title: title, enabled: value(item, "AXEnabled") as? Bool ?? true, checked: value(item, "AXMenuItemMarkChar") != nil,
                         alternate: value(item, "AXMenuItemPrimaryUIElement").map { !CFEqual($0, item) } ?? false, path: p, titles: t,
                         children: children(item).first.map { read($0, p, t) } ?? [])
        }
    }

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

    static func read(_ url: URL) -> [Entry]? {
        guard let menu = open(url) else { return nil }
        let entries = read(menu, [], [])
        AXUIElementPerformAction(menu, "AXCancel" as CFString)
        return entries.isEmpty ? nil : entries
    }
    /// Opens the real menu again and picks the same item, but only if it still has the same title.
    static func choose(_ entry: Entry, in url: URL) {
        guard let menu = open(url) else { return }
        var level = menu, item: AXUIElement?
        for (i, title) in zip(entry.path, entry.titles) {
            let items = children(level)
            guard i < items.count, value(items[i], "AXTitle") as? String ?? "" == title else { AXUIElementPerformAction(menu, "AXCancel" as CFString); return }
            item = items[i]
            if let sub = children(items[i]).first { level = sub }
        }
        if let item { AXUIElementPerformAction(item, "AXPress" as CFString) }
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
