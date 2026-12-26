import AppKit
var failed = 0
func check(_ ok: Bool, _ name: String) { print(ok ? "ok  " : "FAIL", name); if !ok { failed += 1 } }
let F = Layout.finder
var l = Layout()
l.sync(pinned: ["1", "2"], running: ["A", F]); check(l.all == [F, "1", "2", "A"], "Finder, pins, running apps")
l.sync(pinned: ["1", "2"], running: ["A", F, "B"]); check(l.all == [F, "1", "2", "A", "B"], "new apps go last")
l.sync(pinned: ["1", "2"], running: [F, "B"]); check(l.all == [F, "1", "2", "B"], "quit closes the gap")
l.sync(pinned: ["2", "1", "B"], running: [F]); check(l.all == [F, "2", "1", "B"], "order and pinning follow the Dock")
l.sync(pinned: ["2"], running: [F, "1"]); check(l.all == [F, "2", "1"], "unpinned but running stays, once")
let spacer: DockPins.Tile = ["tile-type": "spacer-tile", "tile-data": ["file-label": ""] as DockPins.Tile]
let base = DockPins.adding(.init(id: "a.b", url: URL(fileURLWithPath: "/Applications/My App.app")), name: "My App", to: [spacer])
check(base.count == 2 && DockPins.pins(base) == [.init(id: "a.b", url: URL(string: "file:///Applications/My%20App.app")!)] || DockPins.pins(base).first?.url.path == "/Applications/My App.app", "pin round trip, with a space in the name")
check(DockPins.adding(.init(id: "a.b", url: URL(fileURLWithPath: "/x.app")), name: "x", to: base).count == 2, "no duplicate pins")
check(DockPins.removing("a.b", from: base).count == 1 && DockPins.removing("nope", from: base).count == 2, "unpin removes only that app, spacers stay")
var q = Layout(); q.sync(pinned: ["1", "2", "3"], running: [F, "X", "Y"])
check(q.dropping("1", before: "3").pinned == ["2", "1", "3"], "drag a pin")
check(q.dropping("3", before: F).pinned == ["3", "1", "2"], "nothing goes in front of Finder")
check(q.dropping("1", before: "Y").all == [F, "2", "3", "1", "X", "Y"], "a pin dropped among running apps becomes the last pin")
check(q.dropping("X", before: "2").pinned == ["1", "X", "2", "3"], "running app dropped in front of a pin gets pinned")
check(q.dropping("X", before: nil).all == [F, "1", "2", "3", "Y", "X"] && q.dropping("Y", before: "X").others.filter { $0 != F } == ["Y", "X"], "running apps can be reordered without pinning")
check(q.dropping("2", before: "2") == q && q.dropping("2", before: "3") == q && q.dropping("Y", before: nil) == q && q.dropping(F, before: "3") == q, "dropping in place changes nothing")
check(q.dropping("N", before: nil, pin: true).pinned == ["1", "2", "3", "N"], "app from Finder gets pinned")
let dl = Stack.folder(URL(string: "file:///Users/x/Downloads/")!)
let shelf = DockPins.adding(dl, to: DockPins.adding(.recents, to: [spacer]))
check(DockPins.stacks(shelf) == [.recents, dl] && shelf.count == 3, "folder and Recents round trip")
check(DockPins.adding(.folder(URL(fileURLWithPath: "/Users/x/Downloads")), to: shelf).count == 3, "no duplicate folders, with or without a slash")
let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("notchdock-\(UUID().uuidString)"), a1 = tmp.appendingPathComponent("a"), b1 = tmp.appendingPathComponent("b")
for d in [a1, b1] { try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
func put(_ s: String, _ u: URL) { try! s.write(to: u, atomically: true, encoding: .utf8) }
func get(_ u: URL) -> String? { try? String(contentsOf: u, encoding: .utf8) }
put("new", a1.appendingPathComponent("x.txt")); put("old", b1.appendingPathComponent("x.txt"))
check(Files.put([a1.appendingPathComponent("x.txt")], in: b1, copy: false).isEmpty && get(b1.appendingPathComponent("x.txt")) == "old" && get(b1.appendingPathComponent("x 2.txt")) == "new" && get(a1.appendingPathComponent("x.txt")) == nil, "moving in never overwrites")
check(Files.put([b1.appendingPathComponent("x.txt")], in: a1, copy: true).isEmpty && get(b1.appendingPathComponent("x.txt")) == "old" && get(a1.appendingPathComponent("x.txt")) == "old", "copy keeps the original")
check(Files.put([b1.appendingPathComponent("x.txt")], in: b1, copy: false).isEmpty && get(b1.appendingPathComponent("x 3.txt")) == nil, "dropping into its own folder does nothing")
check(Files.put([a1.appendingPathComponent("missing")], in: b1, copy: false).count == 1, "failures are reported")
let inner = a1.appendingPathComponent("inner"); try! FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
check(Files.put([a1], in: inner, copy: true).count == 1 && Files.put([a1], in: a1, copy: true).count == 1 && (try! FileManager.default.contentsOfDirectory(atPath: inner.path)).isEmpty, "a folder is never copied into itself")
let ab = tmp.appendingPathComponent("ab"); try! FileManager.default.createDirectory(at: ab, withIntermediateDirectories: true)
check(Files.put([a1], in: ab, copy: true).isEmpty, "a folder with a similar name is fine")
let locked = ab.appendingPathComponent("half/locked"); try! FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
try! FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
check(Files.put([ab.appendingPathComponent("half")], in: b1, copy: true).count == 1 && !FileManager.default.fileExists(atPath: b1.appendingPathComponent("half").path), "a failed copy leaves nothing behind")
try! FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)
try? FileManager.default.removeItem(at: tmp)
let mixed = DockPins.adding(.init(id: "c", url: URL(fileURLWithPath: "/c.app")), name: "c", to: base) // spacer, a.b, c
let swapped = DockPins.arranged(["c", "a.b"], in: mixed)
check(DockPins.pins(swapped).map(\.id) == ["c", "a.b"] && swapped.count == 3 && swapped[0]["tile-type"] as? String == "spacer-tile", "reorder keeps spacers in place")
check(DockPins.arranged(["c"], in: mixed).count == 3, "reorder never loses a pin it wasn't told about")
for (a, g, want, n) in [(3, 0x100482001, true, "normal"), (1, 0x100480001, false, "closed"), (1, 0x1000000100480001, true, "minimized"), (1, 0x8100480001, true, "hidden")] as [(UInt32, UInt64, Bool, String)] {
    check(Windows.isOpen(attributes: a, tags: g) == want, "window state: \(n)")
}
let six = ["A", "B", "C", "D", "E", "F"]
check(Plan(six, leftSlots: 6, rightSlots: 3).left == six, "all on the left while they fit")
let p = Plan(six, leftSlots: 4, rightSlots: 3); check(p.left == ["A", "B", "C", "D"] && p.right == ["E", "F"] && p.hidden.isEmpty, "the last ones continue on the right")
let o = Plan(six, leftSlots: 3, rightSlots: 2); check(o.left == ["A", "B", "C"] && o.right == ["D"] && o.hidden == ["E", "F"], "the rest behind +N")
for a in -1...8 { for b in -1...8 {
    let q = Plan(six, leftSlots: a, rightSlots: b)
    if q.left + q.right + q.hidden != six || (a > 0 || b > 0) && q.left.count + q.right.count + (q.hidden.isEmpty ? 0 : 1) > max(0, a) + max(0, b) || q.left.count > max(0, a) { check(false, "every app once, within slots \(a),\(b)") }
} }
print(failed == 0 ? "ALL PASSED" : "\(failed) FAILED"); if failed > 0 { fatalError() }
