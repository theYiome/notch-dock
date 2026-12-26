import AppKit

/// The default Dock's own lists are the only lists: we read them, and edit them when you pin here.
enum DockPins {
    struct Pin: Equatable { var id: String, url: URL }
    typealias Tile = [String: Any]
    private static let domain = "com.apple.dock" as CFString, appsKey = "persistent-apps", foldersKey = "persistent-others"

    private static func tiles(_ key: String) -> [Tile]? {
        CFPreferencesAppSynchronize(domain)
        return CFPreferencesCopyAppValue(key as CFString, domain) as? [Tile]
    }
    private static func url(_ tile: Tile) -> URL? {
        guard let file = (tile["tile-data"] as? Tile)?["file-data"] as? Tile, let s = file["_CFURLString"] as? String else { return nil }
        return s.hasPrefix("file:") ? URL(string: s) : URL(fileURLWithPath: s)
    }
    private static func newTile(_ type: String, _ url: URL, _ data: Tile) -> Tile {
        ["tile-type": type, "GUID": Int(UInt32.random(in: 1...UInt32.max)),
         "tile-data": data.merging(["file-data": ["_CFURLString": url.absoluteString, "_CFURLStringType": 15] as Tile]) { a, _ in a }]
    }

    // MARK: Apps

    static func read() -> [Pin]? { tiles(appsKey).map(pins) }
    static func pins(_ tiles: [Tile]) -> [Pin] {
        var seen = Set<String>()
        return tiles.compactMap { tile in // Spacers and anything unreadable are skipped here but kept in the Dock.
            guard let url = url(tile), let id = (tile["tile-data"] as? Tile)?["bundle-identifier"] as? String ?? Bundle(url: url)?.bundleIdentifier,
                  seen.insert(id).inserted else { return nil }
            return Pin(id: id, url: url)
        }
    }
    private static func appId(_ t: Tile) -> String? { pins([t]).first?.id }
    static func adding(_ pin: Pin, name: String, to tiles: [Tile]) -> [Tile] {
        guard !pins(tiles).contains(where: { $0.id == pin.id }) else { return tiles }
        return tiles + [newTile("file-tile", pin.url, ["bundle-identifier": pin.id, "file-label": name, "file-type": 41])]
    }
    static func removing(_ id: String, from tiles: [Tile]) -> [Tile] { tiles.filter { appId($0) != id } }
    static func arranged(_ ids: [String], in tiles: [Tile]) -> [Tile] { arranged(ids, in: tiles, by: appId) }

    static func set(_ pinned: Bool, _ pin: Pin, name: String) {
        edit(appsKey) { pinned ? adding(pin, name: name, to: $0) : removing(pin.id, from: $0) }
    }
    static func arrange(_ ids: [String], adding new: [(pin: Pin, name: String)]) {
        edit(appsKey) { tiles in arranged(ids, in: new.reduce(tiles) { adding($1.pin, name: $1.name, to: $0) }) }
    }

    // MARK: Folders and Recents

    static func readFolders() -> [Stack]? { tiles(foldersKey).map(stacks) }
    static func stacks(_ tiles: [Tile]) -> [Stack] {
        var seen = Set<String>()
        return tiles.compactMap { stack($0) }.filter { seen.insert($0.id).inserted }
    }
    private static func stack(_ tile: Tile) -> Stack? {
        let data = tile["tile-data"] as? Tile
        switch tile["tile-type"] as? String {
        case "directory-tile": return url(tile).map { .folder($0) }
        case "file-tile": return url(tile).map { .file($0) }
        // The Dock can hold any saved search, but Recents is the only one it offers itself.
        case "smartfolder-tile": return (data?["filelocation"] as? String)?.hasSuffix("myDocuments.cannedSearch") == true ? .recents : nil
        default: return nil
        }
    }
    static func adding(_ s: Stack, to tiles: [Tile]) -> [Tile] {
        guard !stacks(tiles).contains(s) else { return tiles }
        switch s {
        case .folder(let url):
            return tiles + [newTile("directory-tile", url, ["file-label": s.name, "file-type": 2, "arrangement": 2, "displayas": 0, "showas": 0])]
        case .recents:
            return tiles + [["tile-type": "smartfolder-tile", "GUID": Int(UInt32.random(in: 1...UInt32.max)),
                             "tile-data": ["label": "Recents", "filelocation": Stack.recentsSearch.path, "arrangement": 5, "displayas": 0, "viewas": 1,
                                           "preferreditemsize": -1, "FinderFilesOnly": false, "UserFilesOnly": false, "RawQuery": Stack.recentsQuery,
                                           "RawQueryDict": ["SearchScopes": ["kMDQueryScopeMyFiles"]]] as Tile]]
        case .file, .trash: return tiles
        }
    }
    static func pin(_ new: [Stack], order: [String]) { edit(foldersKey) { arranged(order, in: new.reduce($0) { adding($1, to: $0) }, by: { stack($0)?.id }) } }
    static func unpin(_ s: Stack) { edit(foldersKey) { $0.filter { stack($0) != s } } }

    // MARK: Editing

    /// Puts tiles in the given order. Spacers keep their position; tiles not mentioned go last.
    static func arranged(_ ids: [String], in tiles: [Tile], by id: (Tile) -> String?) -> [Tile] {
        let sorted = tiles.filter { id($0) != nil }.enumerated()
            .sorted { a, b in (ids.firstIndex(of: id(a.element)!) ?? .max, a.offset) < (ids.firstIndex(of: id(b.element)!) ?? .max, b.offset) }.map(\.element)
        var next = sorted.makeIterator()
        return tiles.map { id($0) == nil ? $0 : next.next()! }
    }

    private static func edit(_ key: String, _ change: ([Tile]) -> [Tile]) {
        guard let old = tiles(key) else { return } // Unreadable: never risk replacing the list.
        let new = change(old)
        guard !(new as NSArray).isEqual(old as NSArray) else { return }
        CFPreferencesSetAppValue(key as CFString, new as CFArray, domain)
        guard CFPreferencesAppSynchronize(domain) else { return }
        // The Dock only notices outside changes when it restarts. Not a polite quit: it would save its old
        // list over ours on the way out. macOS starts it again at once.
        for dock in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock") { kill(dock.processIdentifier, SIGKILL) }
    }
}
