import Foundation

/// The order of the apps, read left to right like the Dock: Finder, pinned apps, other running apps.
struct Layout: Equatable {
    static let finder = "com.apple.finder"
    private(set) var pinned: [String] = []
    var others: [String] = [] // Running but not pinned, in the order they were opened or dragged to.

    var all: [String] { others.filter { $0 == Self.finder } + pinned + others.filter { $0 != Self.finder } }

    /// `running` are the running apps that aren't pinned. New ones go last.
    mutating func sync(pinned: [String], running: [String]) {
        self.pinned = pinned
        others.removeAll { !running.contains($0) || pinned.contains($0) }
        others += running.filter { !others.contains($0) && !pinned.contains($0) }
    }

    /// Dropping an icon in front of `target` (nil: at the end). As in the Dock, dropping a running app
    /// in front of a pinned one pins it; `pin` forces that, for apps dragged in from Finder.
    func dropping(_ x: String, before target: String?, pin: Bool = false) -> Layout {
        if target == x || x == Self.finder { return self }
        var new = self, v = all.filter { $0 != x }
        let i = target.flatMap { v.firstIndex(of: $0) } ?? v.count
        let amongPins = v[i...].contains(where: pinned.contains)
        v.insert(x, at: i)
        if pinned.contains(x) || amongPins || pin {
            new.pinned = v.filter { pinned.contains($0) || $0 == x }
            new.others.removeAll { $0 == x }
        } else {
            new.others = v.filter { !pinned.contains($0) }
        }
        return new
    }
}

/// The apps cut in two at the notch: the left side fills up first, the rest continues on the right.
/// What fits nowhere goes behind a "+N" button, which uses one slot.
struct Plan: Equatable {
    var left: [String] = [], right: [String] = [], hidden: [String] = []

    init(_ ids: [String], leftSlots: Int, rightSlots: Int) {
        let ls = max(0, leftSlots), rs = max(0, rightSlots)
        let fits = ids.count <= ls + rs ? ids.count : max(0, ls + rs - 1)
        left = Array(ids.prefix(min(ls, fits)))
        right = Array(ids[left.count..<fits])
        hidden = Array(ids[fits...])
    }
}
