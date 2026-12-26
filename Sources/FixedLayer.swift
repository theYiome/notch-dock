import AppKit

/// Puts our windows in their own always-visible space, so they stay put while desktops slide.
/// Private SkyLight calls; if they disappear, the strip simply slides with the desktop again.
enum FixedLayer {
    private static let lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static func load<T>(_ name: String, _ type: T.Type) -> T? { dlsym(lib, name).map { unsafeBitCast($0, to: type) } }
    private static let conn = load("SLSMainConnectionID", (@convention(c) () -> Int32).self)?() ?? 0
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
    /// Whether a screen is showing a full-screen app. False if the call disappears.
    static func isFullScreen(_ display: CGDirectDisplayID) -> Bool {
        guard let copy = load("SLSCopyManagedDisplaySpaces", (@convention(c) (Int32) -> Unmanaged<CFArray>?).self),
              let all = copy(conn)?.takeRetainedValue() as? [[String: Any]] else { return false }
        let id = CGDisplayCreateUUIDFromDisplayID(display).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }
        let mine = all.first { $0["Display Identifier"] as? String == id } ?? all.first // One entry for all, if the screens share their desktops.
        return (mine?["Current Space"] as? [String: Any])?["type"] as? Int == 4
    }
    static func add(_ w: NSWindow) {
        guard let space, let move = load("SLSSpaceAddWindowsAndRemoveFromSpaces", (@convention(c) (Int32, UInt64, CFArray, Int32) -> Int32).self) else { return }
        _ = move(conn, space, [NSNumber(value: w.windowNumber)] as CFArray, 7)
    }
}
