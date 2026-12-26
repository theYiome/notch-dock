import Foundation

/// Which side of the notch each app sits on. Index 0 is always the icon next to the notch.
/// Pinned apps come first, in the default Dock's order read left to right across the notch.
/// Other running apps sit on the outer ends and never change sides while they run.
struct Layout: Equatable {
    private(set) var pinned: [String] = []
    var outerLeft: [String] = [], outerRight: [String] = []

    private var split: Int { (pinned.count + 1) / 2 }
    var left: [String] { pinned.prefix(split).reversed() + outerLeft }
    var right: [String] { Array(pinned.dropFirst(split)) + outerRight }
    var all: [String] { left + right }

    /// `others` are the running apps that aren't pinned; new ones go to the shorter side, left on a tie.
    /// `rightExtras` counts Downloads and Trash, which share the right side.
    mutating func sync(pinned: [String], others: [String], rightExtras: Int = 0) {
        self.pinned = pinned
        outerLeft.removeAll { !others.contains($0) || pinned.contains($0) }
        outerRight.removeAll { !others.contains($0) || pinned.contains($0) || outerLeft.contains($0) }
        for id in others where !all.contains(id) {
            if left.count <= right.count + rightExtras { outerLeft.append(id) } else { outerRight.append(id) }
        }
    }

    /// All icons as seen on screen, left to right.
    var visual: [String] { left.reversed() + right }

    /// Dropping an icon in front of `target` (nil: at the right end of that side). As in the Dock, dropping
    /// a running app between two pinned ones pins it; `pin` forces that, for apps dragged in from Finder.
    func dropping(_ x: String, before target: String?, onLeft: Bool, pin: Bool = false) -> Layout {
        if target == x { return self }
        var new = self, v = visual.filter { $0 != x }
        let i = target.flatMap { v.firstIndex(of: $0) } ?? (onLeft ? right.first { $0 != x }.flatMap { v.firstIndex(of: $0) } : nil) ?? v.count
        v.insert(x, at: i)
        let between = i > 0 && i < v.count - 1 && pinned.contains(v[i - 1]) && pinned.contains(v[i + 1])
        if pinned.contains(x) || between || pin {
            new.pinned = v.filter { pinned.contains($0) || $0 == x }
            new.outerLeft.removeAll { $0 == x }; new.outerRight.removeAll { $0 == x }
        } else if let first = v.firstIndex(where: pinned.contains), let last = v.lastIndex(where: pinned.contains) {
            new.outerLeft = v[..<first].reversed()
            new.outerRight = Array(v[(last + 1)...])
        } else {
            new.outerLeft = v.filter { $0 == x ? onLeft : outerLeft.contains($0) }.reversed()
            new.outerRight = v.filter { $0 == x ? !onLeft : outerRight.contains($0) }
        }
        return new
    }
}

/// What fits on screen. Hidden apps go behind a "+N" button, which uses one slot.
struct Plan: Equatable {
    var left: [String] = [], leftHidden: [String] = []
    var right: [String] = [], rightHidden: [String] = []

    init(_ l: Layout, leftSlots: Int, rightSlots: Int) {
        let ls = max(0, leftSlots), rs = max(0, rightSlots)
        // A side with no room at all hands its apps to the other side's "+N".
        (left, leftHidden) = Plan.fit(l.left, ls, extra: rs == 0 ? l.right : [])
        (right, rightHidden) = Plan.fit(l.right, rs, extra: ls == 0 ? l.left : [])
    }

    private static func fit(_ ids: [String], _ slots: Int, extra: [String]) -> ([String], [String]) {
        if slots == 0 { return ([], []) }
        if ids.count <= slots && extra.isEmpty { return (ids, []) }
        let n = min(ids.count, slots - 1)
        return (Array(ids[..<n]), Array(ids[n...]) + extra)
    }
}
