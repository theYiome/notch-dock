import AppKit

/// Finds private window server calls. Each one may be missing after a macOS update, so every use has a fallback.
enum SkyLight {
    private static let lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    static func load<T>(_ name: String, _ type: T.Type) -> T? { dlsym(lib, name).map { unsafeBitCast($0, to: type) } }
    static let connection = load("SLSMainConnectionID", (@convention(c) () -> Int32).self)?() ?? 0
}
