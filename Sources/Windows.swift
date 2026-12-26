import AppKit

/// Counts open windows per process, including minimized, hidden and other-desktop ones.
/// Uses private SkyLight calls because no public API tells a closed window from a minimized
/// one without Accessibility. If Apple removes them, counts are empty and no dots are shown.
enum Windows {
    private typealias Query = @convention(c) (Int32, CFArray, Int32) -> Unmanaged<CFTypeRef>?
    private typealias Copy = @convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?
    private typealias Advance = @convention(c) (CFTypeRef) -> Bool
    private typealias Get32 = @convention(c) (CFTypeRef) -> UInt32
    private typealias Get64 = @convention(c) (CFTypeRef) -> UInt64
    private struct API { let conn: Int32, query: Query, copy: Copy, advance: Advance, id: Get32, parent: Get32, attributes: Get32, tags: Get64 }

    private static let api: API? = {
        guard let lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY) else { return nil }
        func load<T>(_ name: String, _ type: T.Type) -> T? { dlsym(lib, name).map { unsafeBitCast($0, to: type) } }
        guard let conn = load("SLSMainConnectionID", (@convention(c) () -> Int32).self),
              let query = load("SLSWindowQueryWindows", Query.self), let copy = load("SLSWindowQueryResultCopyWindows", Copy.self),
              let advance = load("SLSWindowIteratorAdvance", Advance.self), let id = load("SLSWindowIteratorGetWindowID", Get32.self),
              let parent = load("SLSWindowIteratorGetParentID", Get32.self), let attributes = load("SLSWindowIteratorGetAttributes", Get32.self),
              let tags = load("SLSWindowIteratorGetTags", Get64.self) else { return nil }
        return API(conn: conn(), query: query, copy: copy, advance: advance, id: id, parent: parent, attributes: attributes, tags: tags)
    }()

    static func isOpen(attributes: UInt32, tags: UInt64) -> Bool {
        let shown = attributes & 0x2 != 0, minimized = tags & (1 << 60) != 0, appHidden = tags & (1 << 39) != 0
        return shown || minimized || appHidden
    }

    static func counts(for pids: Set<pid_t>) -> [pid_t: Int] {
        guard let api, let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [:] }
        var owner: [UInt32: pid_t] = [:]
        for w in list {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid), w[kCGWindowLayer as String] as? Int == 0,
                  let id = w[kCGWindowNumber as String] as? UInt32, let d = w[kCGWindowBounds as String] as? NSDictionary,
                  let b = CGRect(dictionaryRepresentation: d), b.width >= 100, b.height >= 60 else { continue } // Skips menu bars and helpers.
            owner[id] = pid
        }
        guard !owner.isEmpty, let q = api.query(api.conn, owner.keys.map { NSNumber(value: $0) } as CFArray, Int32(owner.count))?.takeRetainedValue(),
              let it = api.copy(q)?.takeRetainedValue() else { return [:] }
        var result: [pid_t: Int] = [:]
        while api.advance(it) {
            guard api.parent(it) == 0, isOpen(attributes: api.attributes(it), tags: api.tags(it)), let pid = owner[api.id(it)] else { continue }
            result[pid, default: 0] += 1
        }
        return result
    }
}
