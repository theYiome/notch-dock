import AppKit
var failed = 0
func check(_ ok: Bool, _ name: String) { print(ok ? "ok  " : "FAIL", name); if !ok { failed += 1 } }
var l = Layout()
l.sync(pinned: [], others: ["A"]); check(l.left == ["A"] && l.right == [], "1 app goes left")
l.sync(pinned: [], others: ["A", "B", "C", "D"]); check(l.left == ["A", "C"] && l.right == ["B", "D"], "grows outward, alternating")
l.sync(pinned: [], others: ["B", "C", "D"]); check(l.left == ["C"] && l.right == ["B", "D"], "quit closes the gap, nobody switches side")
l.sync(pinned: [], others: ["B", "C", "D", "E"]); check(l.left == ["C", "E"], "next app fills the shorter side")
let seven = ["1", "2", "3", "4", "5", "6", "7"]
var d = Layout(); d.sync(pinned: seven, others: ["Finder", "Tail"])
check(d.left.reversed() + d.right == ["Tail", "1", "2", "3", "4", "5", "6", "7", "Finder"], "pins read left to right in Dock order, others outside")
d.sync(pinned: seven, others: ["Finder"]); check(d.left.reversed() + d.right == seven + ["Finder"], "pins don't move when other apps quit")
d.sync(pinned: ["2", "1"], others: ["Finder"]); check(d.left == ["2"] && d.right == ["1", "Finder"], "reordering follows the Dock")
d.sync(pinned: ["2"], others: ["Finder", "1"]); check(Set(d.all) == ["1", "2", "Finder"] && d.all.count == 3, "unpinned but running stays, once")
let spacer: DockPins.Tile = ["tile-type": "spacer-tile", "tile-data": ["file-label": ""] as DockPins.Tile]
let base = DockPins.adding(.init(id: "a.b", url: URL(fileURLWithPath: "/Applications/My App.app")), name: "My App", to: [spacer])
check(base.count == 2 && DockPins.pins(base) == [.init(id: "a.b", url: URL(string: "file:///Applications/My%20App.app")!)] || DockPins.pins(base).first?.url.path == "/Applications/My App.app", "pin round trip, with a space in the name")
check(DockPins.adding(.init(id: "a.b", url: URL(fileURLWithPath: "/x.app")), name: "x", to: base).count == 2, "no duplicate pins")
check(DockPins.removing("a.b", from: base).count == 1 && DockPins.removing("nope", from: base).count == 2, "unpin removes only that app, spacers stay")
var q = Layout(); q.sync(pinned: ["1", "2", "3", "4"], others: ["X", "Y"]) // X 1 2 | 3 4 Y
check(q.visual == ["X", "1", "2", "3", "4", "Y"], "drag: starting order")
check(q.dropping("1", before: "4", onLeft: false).visual == ["X", "2", "3", "1", "4", "Y"], "drag a pin across the notch")
check(q.dropping("4", before: "X", onLeft: true).pinned == ["4", "1", "2", "3"], "a pin dropped past the outer apps becomes the first pin")
check(q.dropping("X", before: "2", onLeft: true).pinned == ["1", "X", "2", "3", "4"], "running app dropped between pins gets pinned")
let moved = q.dropping("X", before: nil, onLeft: false)
check(moved.pinned == q.pinned && moved.outerRight == ["Y", "X"] && moved.outerLeft.isEmpty, "running app dragged to the other end")
check(q.dropping("2", before: "2", onLeft: true) == q && q.dropping("2", before: nil, onLeft: true) == q && q.dropping("2", before: "3", onLeft: false) == q, "dropping in place changes nothing")
check(q.dropping("N", before: nil, onLeft: false, pin: true).pinned == ["1", "2", "3", "4", "N"], "app from Finder gets pinned")
var ex = Layout(); ex.sync(pinned: ["1", "2"], others: ["A", "B", "C"], rightExtras: 2)
check(ex.outerLeft == ["A", "B", "C"] && ex.outerRight.isEmpty, "Downloads and Trash count towards the right side")
let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("notchdock-\(UUID().uuidString)"), a1 = tmp.appendingPathComponent("a"), b1 = tmp.appendingPathComponent("b")
for d in [a1, b1] { try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
func put(_ s: String, _ u: URL) { try! s.write(to: u, atomically: true, encoding: .utf8) }
func get(_ u: URL) -> String? { try? String(contentsOf: u, encoding: .utf8) }
put("new", a1.appendingPathComponent("x.txt")); put("old", b1.appendingPathComponent("x.txt"))
check(Files.put([a1.appendingPathComponent("x.txt")], in: b1, copy: false).isEmpty && get(b1.appendingPathComponent("x.txt")) == "old" && get(b1.appendingPathComponent("x 2.txt")) == "new" && get(a1.appendingPathComponent("x.txt")) == nil, "moving in never overwrites")
check(Files.put([b1.appendingPathComponent("x.txt")], in: a1, copy: true).isEmpty && get(b1.appendingPathComponent("x.txt")) == "old" && get(a1.appendingPathComponent("x.txt")) == "old", "copy keeps the original")
check(Files.put([b1.appendingPathComponent("x.txt")], in: b1, copy: false).isEmpty && get(b1.appendingPathComponent("x 3.txt")) == nil, "dropping into its own folder does nothing")
check(Files.put([a1.appendingPathComponent("missing")], in: b1, copy: false).count == 1, "failures are reported")
try? FileManager.default.removeItem(at: tmp)
var np = Layout(); np.sync(pinned: [], others: ["A", "B", "C"]) // C A | B
check(np.dropping("A", before: "B", onLeft: false).outerRight == ["A", "B"], "no pins: side follows the drop")
let mixed = DockPins.adding(.init(id: "c", url: URL(fileURLWithPath: "/c.app")), name: "c", to: base) // spacer, a.b, c
let swapped = DockPins.arranged(["c", "a.b"], in: mixed)
check(DockPins.pins(swapped).map(\.id) == ["c", "a.b"] && swapped.count == 3 && swapped[0]["tile-type"] as? String == "spacer-tile", "reorder keeps spacers in place")
check(DockPins.arranged(["c"], in: mixed).count == 3, "reorder never loses a pin it wasn't told about")
for (a, g, want, n) in [(3, 0x100482001, true, "normal"), (1, 0x100480001, false, "closed"), (1, 0x1000000100480001, true, "minimized"), (1, 0x8100480001, true, "hidden")] as [(UInt32, UInt64, Bool, String)] {
    check(Windows.isOpen(attributes: a, tags: g) == want, "window state: \(n)")
}
var six = Layout(); six.sync(pinned: [], others: ["A", "B", "C", "D", "E", "F"])
check(Plan(six, leftSlots: 3, rightSlots: 3).leftHidden.isEmpty, "exact fit shows all")
let p = Plan(six, leftSlots: 2, rightSlots: 5)
check(p.left == ["A"] && p.leftHidden == ["C", "E"] && p.right.count == 3, "outermost collapse into +N")
let z = Plan(six, leftSlots: 0, rightSlots: 5)
check(z.left.isEmpty && z.right == ["B", "D", "F"] && z.rightHidden == ["A", "C", "E"], "no room left: other side's +N")
for a in -1...8 { for b in -1...8 where a > 0 || b > 0 {
    let q = Plan(six, leftSlots: a, rightSlots: b)
    let every = q.left + q.leftHidden + q.right + q.rightHidden
    if every.sorted() != six.all.sorted() || q.left.count + (q.leftHidden.isEmpty ? 0 : 1) > max(0, a) || q.right.count + (q.rightHidden.isEmpty ? 0 : 1) > max(0, b) { check(false, "every app once, within slots \(a),\(b)") }
} }
print(failed == 0 ? "ALL PASSED" : "\(failed) FAILED"); if failed > 0 { fatalError() }
