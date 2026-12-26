import AppKit

/// The default Dock's own list of pinned apps is the only list: we read it, and edit it when you pin here.
enum DockPins {
    struct Pin: Equatable { var id: String, url: URL }
    typealias Tile = [String: Any]
    private static let domain = "com.apple.dock" as CFString, key = "persistent-apps" as CFString

    private static func tiles() -> [Tile]? {
        CFPreferencesAppSynchronize(domain)
        return CFPreferencesCopyAppValue(key, domain) as? [Tile]
    }
    static func read() -> [Pin]? { tiles().map(pins) }

    static func pins(_ tiles: [Tile]) -> [Pin] {
        var seen = Set<String>()
        return tiles.compactMap { tile in // Spacers and anything unreadable are skipped here but kept in the Dock.
            guard let data = tile["tile-data"] as? Tile, let file = data["file-data"] as? Tile,
                  let s = file["_CFURLString"] as? String, let url = s.hasPrefix("file:") ? URL(string: s) : URL(fileURLWithPath: s),
                  let id = data["bundle-identifier"] as? String ?? Bundle(url: url)?.bundleIdentifier, seen.insert(id).inserted else { return nil }
            return Pin(id: id, url: url)
        }
    }
    static func adding(_ pin: Pin, name: String, to tiles: [Tile]) -> [Tile] {
        guard !pins(tiles).contains(where: { $0.id == pin.id }) else { return tiles }
        return tiles + [["tile-type": "file-tile", "GUID": Int(UInt32.random(in: 1...UInt32.max)),
                         "tile-data": ["bundle-identifier": pin.id, "file-label": name, "file-type": 41,
                                       "file-data": ["_CFURLString": pin.url.absoluteString, "_CFURLStringType": 15] as Tile] as Tile]]
    }
    static func removing(_ id: String, from tiles: [Tile]) -> [Tile] {
        tiles.filter { pins([$0]).first?.id != id }
    }

    /// Puts pins in the given order. Spacers keep their position; pins not mentioned go last.
    static func arranged(_ ids: [String], in tiles: [Tile]) -> [Tile] {
        func id(_ t: Tile) -> String? { pins([t]).first?.id }
        let sorted = tiles.filter { id($0) != nil }.enumerated()
            .sorted { a, b in (ids.firstIndex(of: id(a.element)!) ?? .max, a.offset) < (ids.firstIndex(of: id(b.element)!) ?? .max, b.offset) }.map(\.element)
        var next = sorted.makeIterator()
        return tiles.map { id($0) == nil ? $0 : next.next()! }
    }

    static func set(_ pinned: Bool, _ pin: Pin, name: String) {
        edit { pinned ? adding(pin, name: name, to: $0) : removing(pin.id, from: $0) }
    }
    static func arrange(_ ids: [String], adding new: (pin: Pin, name: String)? = nil) {
        edit { tiles in arranged(ids, in: new.map { adding($0.pin, name: $0.name, to: tiles) } ?? tiles) }
    }

    private static func edit(_ change: ([Tile]) -> [Tile]) {
        guard let old = tiles() else { return } // Unreadable: never risk replacing the list.
        let new = change(old)
        guard new.count != old.count || pins(new) != pins(old) else { return }
        CFPreferencesSetAppValue(key, new as CFArray, domain)
        guard CFPreferencesAppSynchronize(domain) else { return }
        // The Dock only notices outside changes when it restarts. Not a polite quit: it would save its old
        // list over ours on the way out. macOS starts it again at once.
        for dock in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock") { kill(dock.processIdentifier, SIGKILL) }
    }
}
