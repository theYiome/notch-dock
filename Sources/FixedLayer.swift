import AppKit

/// Puts our windows in their own always-visible space, so they stay put while desktops slide.
/// Private SkyLight calls; if they disappear, the strip simply slides with the desktop again.
enum FixedLayer {
    private static let lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    fileprivate static func load<T>(_ name: String, _ type: T.Type) -> T? { dlsym(lib, name).map { unsafeBitCast($0, to: type) } }
    fileprivate static let conn = load("SLSMainConnectionID", (@convention(c) () -> Int32).self)?() ?? 0
    private static let space: UInt64? = {
        guard let create = load("SLSSpaceCreate", (@convention(c) (Int32, Int32, Int32) -> UInt64).self),
              let level = load("SLSSpaceSetAbsoluteLevel", (@convention(c) (Int32, UInt64, Int32) -> Int32).self),
              let show = load("SLSShowSpaces", (@convention(c) (Int32, CFArray) -> Int32).self) else { return nil }
        let s = create(conn, 1, 0)
        guard s != 0 else { return nil }
        _ = level(conn, s, 1)
        _ = show(conn, [NSNumber(value: s)] as CFArray)
        return s
    }()
    static func add(_ w: NSWindow) {
        guard let space, let move = load("SLSSpaceAddWindowsAndRemoveFromSpaces", (@convention(c) (Int32, UInt64, CFArray, Int32) -> Int32).self) else { return }
        _ = move(conn, space, [NSNumber(value: w.windowNumber)] as CFArray, 7)
    }
}

/// The desktops and full-screen apps of one screen, in order. Private calls again; without them the screen
/// seems to have a single desktop.
struct Desktops {
    var isFullScreen = false
    /// The apps one swipe away, front to back. Empty: a desktop without windows. Nil: nothing on that side.
    var previous: [pid_t]?, next: [pid_t]?

    init(on display: CGDirectDisplayID, neighbours: Bool) {
        guard let copy = FixedLayer.load("SLSCopyManagedDisplaySpaces", (@convention(c) (Int32) -> Unmanaged<CFArray>?).self),
              let all = copy(FixedLayer.conn)?.takeRetainedValue() as? [[String: Any]] else { return }
        let id = CGDisplayCreateUUIDFromDisplayID(display).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }
        let mine = all.first { $0["Display Identifier"] as? String == id } ?? all.first // One entry for all, if the screens share their desktops.
        guard let current = mine?["Current Space"] as? [String: Any], let spaces = mine?["Spaces"] as? [[String: Any]] else { return }
        isFullScreen = current["type"] as? Int == 4
        guard neighbours, let i = spaces.firstIndex(where: { $0["id64"] as? UInt64 == current["id64"] as? UInt64 }) else { return }
        let windows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        if i > 0 { previous = Self.apps(in: spaces[i - 1], windows) }
        if i + 1 < spaces.count { next = Self.apps(in: spaces[i + 1], windows) }
    }

    private static func apps(in space: [String: Any], _ windows: [[String: Any]]) -> [pid_t] {
        typealias Copy = @convention(c) (Int32, UInt32, CFArray, UInt32, UnsafeMutablePointer<UInt64>, UnsafeMutablePointer<UInt64>) -> Unmanaged<CFArray>?
        var set: UInt64 = 0, clear: UInt64 = 0, found: [pid_t] = []
        if let id = space["id64"] as? UInt64, let copy = FixedLayer.load("SLSCopyWindowsWithOptionsAndTags", Copy.self) {
            let here = copy(FixedLayer.conn, 0, [NSNumber(value: id)] as CFArray, 2, &set, &clear)?.takeRetainedValue() as? [UInt32] ?? []
            for number in here {
                guard let w = windows.first(where: { $0[kCGWindowNumber as String] as? UInt32 == number }), w[kCGWindowLayer as String] as? Int == 0,
                      w[kCGWindowAlpha as String] as? Double ?? 1 > 0, let d = w[kCGWindowBounds as String] as? NSDictionary,
                      let b = CGRect(dictionaryRepresentation: d), b.width >= 100, b.height >= 60, // Skips helpers.
                      let pid = w[kCGWindowOwnerPID as String] as? pid_t, !found.contains(pid), NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular else { continue }
                found.append(pid)
            }
        }
        if found.isEmpty { found = (space["pid"] as? pid_t).map { [$0] } ?? space["pid"] as? [pid_t] ?? [] } // A full-screen app names its owner.
        return found
    }
}
