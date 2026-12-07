import Foundation
// Alarm gate (AlarmGate.swift). Run:
//   snippets/scripts/run_tests.sh

var failures = 0, checks = 0
func expect(_ ok: Bool, _ what: @autoclosure () -> String) { checks += 1; if !ok { failures += 1; print("FAIL", what()) } }

let W = 0.5, D = 0.8
func obj(_ d: Double, id: Int = 1, inPath: Bool = true) -> AlarmGateObject { AlarmGateObject(id: id, distance: d, lateral: 0, inPath: inPath, closingHint: nil) }
// Runs frames at `hz`; the object closes at `closing` m/s from `d0`. Returns the decisions.
func run(_ g: inout AlarmGate, from t0: Double = 0, seconds: Double, hz: Double = 10, risk: Double?, speed: Double?, d0: Double?, closing: Double = 0,
         inPath: Bool = true, pathKnown: Bool = true, id: Int = 1) -> [AlarmGateDecision] {
    var out: [AlarmGateDecision] = []
    let n = Int(seconds*hz)
    for k in 0...n {
        let t = t0+Double(k)/hz
        let o = d0.map { AlarmGateObject(id: id, distance: $0-closing*(t-t0), lateral: 0, inPath: inPath, closingHint: nil) }
        out.append(g.evaluate(AlarmGateInput(t: t, risk: risk, warnThreshold: W, dangerThreshold: D, egoSpeed: speed, object: o, pathKnown: pathKnown)))
    }
    return out
}
func level(_ d: [AlarmGateDecision]) -> AlarmGateLevel { d.last!.level }

// Rule 1: crawling (2 m/s): a high learned risk with an object 8 m ahead closing at 2 m/s (TTC 4 s) stays silent.
do { var g = AlarmGate(); let d = run(&g, seconds: 2, risk: 0.95, speed: 2.0, d0: 8, closing: 1.0)
     expect(d.allSatisfy { !$0.allowed }, "rule 1: crawling, TTC 8 s: no alarm"); expect(d.last!.reason == "slow_speed", "rule 1 reason") }
// Rule 1 exception: crawling but TTC < 1 s alarms.
do { var g = AlarmGate(); let d = run(&g, seconds: 1, risk: 0.95, speed: 2.0, d0: 4, closing: 3.5)
     expect(d.contains { $0.allowed }, "rule 1: crawling with TTC < 1 s alarms") }
// Speed exactly at the limit is not "slow".
do { var g = AlarmGate(); let d = run(&g, seconds: 1, risk: 0.6, speed: 2.5, d0: 20, closing: 2)
     expect(d.contains { $0.level == .warn }, "rule 1: 2.5 m/s is not crawling") }
// Unknown speed is treated as moving.
do { var g = AlarmGate(); let d = run(&g, seconds: 1, risk: 0.6, speed: nil, d0: 20, closing: 2)
     expect(d.contains { $0.level == .warn }, "unknown speed treated as moving") }

// Rule 2: warn needs risk >= warn AND an object within 40 m (or TTC < 4 s) ...
do { var g = AlarmGate(); let d = run(&g, seconds: 1.5, risk: 0.6, speed: 15, d0: 60, closing: 0)
     expect(d.allSatisfy { !$0.allowed }, "rule 2: object 60 m ahead, not closing: no warn"); expect(d.last!.reason == "object_far", "rule 2 reason") }
do { var g = AlarmGate(); let d = run(&g, seconds: 1.5, risk: 0.6, speed: 15, d0: 60, closing: 20)   // TTC 3 s at start, closes
     expect(d.contains { $0.level == .warn }, "rule 2: far object but TTC < 4 s: warn") }
do { var g = AlarmGate(); let d = run(&g, seconds: 1.5, risk: 0.3, speed: 15, d0: 20, closing: 5)
     expect(d.allSatisfy { !$0.allowed }, "rule 2: risk below warn: nothing") }
do { var g = AlarmGate(); let d = run(&g, seconds: 1.5, risk: 0.6, speed: 15, d0: 30, closing: 0)
     expect(d.contains { $0.level == .warn }, "rule 2: object 30 m ahead: warn") }
// ... and nothing near the path while the path is known: suppressed.
do { var g = AlarmGate(); let d = run(&g, seconds: 1.5, risk: 0.9, speed: 15, d0: nil)
     expect(d.contains { $0.allowed } && d.last!.reason == "no_object_unverified", "rule 2 (changed 1/12): path known, no object near it: NOT suppressed, unknown != clear") }
// YOLO is signs-only (3/12/2026): no vision vehicles reach the gate. With risk above warn, no tracks and no lead (nothing near the path,
// whether or not the path is known), the learned warning still fires, at both levels; only the speed rule (crawling) may hold it.
for known in [true, false] {
    var g = AlarmGate(); let d = run(&g, seconds: 1.5, risk: 0.6, speed: 15, d0: nil, pathKnown: known)
    expect(d.contains { $0.level == .warn }, "no vehicles (path known \(known)): warn above the warn risk still fires")
    var g2 = AlarmGate(); let d2 = run(&g2, seconds: 1.5, risk: 0.95, speed: 15, d0: nil, pathKnown: known)
    expect(d2.contains { $0.level == .danger }, "no vehicles (path known \(known)): danger above the danger risk still fires")
    var g3 = AlarmGate(); let d3 = run(&g3, seconds: 1.5, risk: 0.6, speed: nil, d0: nil, pathKnown: known)
    expect(d3.contains { $0.level == .warn }, "no vehicles, speed unknown (path known \(known)): still fires")
}
// Hold: a single-evaluation risk spike does not warn; 2 evaluations over >= 0.4 s do.
do { var g = AlarmGate(); var d: [AlarmGateDecision] = []
     d += run(&g, seconds: 0.5, risk: 0.1, speed: 15, d0: 25)
     d.append(g.evaluate(AlarmGateInput(t: 0.6, risk: 0.9, warnThreshold: W, dangerThreshold: D, egoSpeed: 15, object: obj(25), pathKnown: true)))
     d.append(g.evaluate(AlarmGateInput(t: 0.7, risk: 0.1, warnThreshold: W, dangerThreshold: D, egoSpeed: 15, object: obj(25), pathKnown: true)))
     expect(d.allSatisfy { !$0.allowed }, "hold: single spike does not warn") }
do { var g = AlarmGate(); let d = run(&g, seconds: 1.0, risk: 0.6, speed: 15, d0: 25)
     let first = d.firstIndex { $0.level == .warn }
     expect(first != nil && first! >= 4, "hold: warn only after >= 0.4 s (first at index \(first ?? -1))")
     expect(d[1].reason.hasPrefix("hold"), "hold reason") }

// Rule 3: danger needs TTC < 2.5 s or headway; otherwise it is downgraded to warn.
do { var g = AlarmGate(); let d = run(&g, seconds: 1.5, risk: 0.95, speed: 15, d0: 30, closing: 3)    // TTC 10 s, 30 m > 15 m headway
     expect(d.contains { $0.level == .warn } && !d.contains { $0.level == .danger }, "rule 3: high risk, TTC 10 s, far: warn only") }
do { var g = AlarmGate(); let d = run(&g, seconds: 1.5, risk: 0.95, speed: 15, d0: 20, closing: 10)   // TTC 2 s
     expect(d.contains { $0.level == .danger }, "rule 3: TTC 2 s: danger") }
do { var g = AlarmGate(); let d = run(&g, seconds: 1.5, risk: 0.95, speed: 20, d0: 18, closing: 1)    // 18 m < 20 m headway, closing
     expect(d.contains { $0.level == .danger }, "rule 3: inside 1 s headway and closing: danger") }
do { var g = AlarmGate(); let d = run(&g, seconds: 1.5, risk: 0.95, speed: 20, d0: 18, closing: 0)    // not closing, TTC nil
     expect(!d.contains { $0.level == .danger }, "rule 3: headway without closing is not danger") }
// Geometric emergency: no learned risk at all, TTC < 1.2 s in path, speed > 5 m/s: danger at once.
do { var g = AlarmGate(); let d = run(&g, seconds: 1.0, risk: nil, speed: 12, d0: 14, closing: 12)    // TTC 1.17 -> 0.. closes
     let e = d.first { $0.emergency }
     expect(e != nil && e!.level == .danger, "rule 3: emergency danger without learned risk") }
do { var g = AlarmGate(); let d = run(&g, seconds: 1.0, risk: nil, speed: 4, d0: 10, closing: 9)      // too slow for emergency
     expect(!d.contains { $0.emergency }, "emergency needs ego speed > 5 m/s") }
do { var g = AlarmGate(); let d = run(&g, seconds: 1.0, risk: nil, speed: 12, d0: 14, closing: 12, inPath: false)
     expect(!d.contains { $0.emergency }, "emergency needs an in-path object") }

// Rule 4: cooldown. A warn episode ends; the same level cannot come back within 3 s, but danger escalation can.
do { var g = AlarmGate()
     _ = run(&g, from: 0, seconds: 1.0, risk: 0.6, speed: 15, d0: 25)                                   // warn on
     let gap = run(&g, from: 1.1, seconds: 1.0, risk: 0.1, speed: 15, d0: 25)                           // risk drops: alarm ends
     expect(gap.last!.level == .none, "cooldown: alarm ended")
     let again = run(&g, from: 2.2, seconds: 1.0, risk: 0.6, speed: 15, d0: 25)                         // 1 s after the end: blocked
     expect(again.allSatisfy { !$0.allowed } && again.last!.reason == "cooldown", "cooldown: same level blocked within 3 s (\(again.last!.reason))")
     let later = run(&g, from: 6.0, seconds: 1.0, risk: 0.6, speed: 15, d0: 25)
     expect(later.last!.level == .warn, "cooldown: allowed again after 3 s") }
do { var g = AlarmGate()
     _ = run(&g, from: 0, seconds: 1.0, risk: 0.6, speed: 15, d0: 25)
     let esc = run(&g, from: 1.1, seconds: 1.0, risk: 0.95, speed: 15, d0: 20, closing: 10)             // escalates while warn is active
     expect(esc.contains { $0.level == .danger }, "cooldown: escalation to danger is not blocked") }
// Release hysteresis: a 0.2 s dropout does not end the alarm.
do { var g = AlarmGate()
     _ = run(&g, from: 0, seconds: 1.0, risk: 0.6, speed: 15, d0: 25)
     let drop = run(&g, from: 1.1, seconds: 0.2, risk: 0.1, speed: 15, d0: 25)
     let back = run(&g, from: 1.4, seconds: 0.5, risk: 0.6, speed: 15, d0: 25)
     expect(drop.allSatisfy { $0.level == .warn } && back.allSatisfy { $0.level == .warn }, "release: short dropout keeps the alarm, no cooldown block") }

// Rule 5: no path / distance this frame -> learned risk with rule 1 and the hold only.
do { var g = AlarmGate(); let d = run(&g, seconds: 1.0, risk: 0.6, speed: 15, d0: nil, pathKnown: false)
     let first = d.firstIndex { $0.level == .warn }
     expect(first != nil && first! >= 4, "rule 5: fallback warns after the hold") ; expect(d.last!.reason == "fallback_no_path", "rule 5 reason") }
do { var g = AlarmGate(); let d = run(&g, seconds: 1.0, risk: 0.95, speed: 1.0, d0: nil, pathKnown: false)
     expect(d.allSatisfy { !$0.allowed }, "rule 5: fallback still obeys rule 1") }
do { var g = AlarmGate(); let d = run(&g, seconds: 1.0, risk: 0.95, speed: 15, d0: nil, pathKnown: false)
     expect(d.last!.level == .danger, "rule 5: fallback danger from the learned risk") }

// Closing speed from the distance history, and the object-id change resets it.
do { var g = AlarmGate(); let d = run(&g, seconds: 1.0, risk: 0.6, speed: 15, d0: 30, closing: 6)
     expect(abs((d.last!.closing ?? 0)-6) < 0.01, "closing speed from history: \(d.last!.closing ?? -1)")
     expect(abs((d.last!.ttc ?? 0)-24/6) < 0.2, "ttc = distance / closing: \(d.last!.ttc ?? -1)") }

// ---- The 3-D map (rules 6 and 7). Speed 3 m/s needs 10 m clear, 8 m/s needs 20 m, above 12 m/s more than the map covers.
func rows(block: Double? = nil, cells: Int = 4, seen: Int = 8) -> WorldRows {
    var r = WorldRows(); r.seen = [UInt8](repeating: UInt8(seen), count: WorldRows.count)
    if let b = block { r.blocked[Int(b/WorldRows.size)] = UInt8(cells) }
    return r
}
func ahead(t: Double, block: Double? = nil, cells: Int = 4, seen: Int = 8, closing: Double? = nil, maps: Int = 3, reliable: Bool = true) -> WorldAhead {
    let r = rows(block: block, cells: cells, seen: seen)
    return WorldAhead(time: t, maps: maps, reliable: reliable, shares: [0, 0, 0, 0], nearest: r.nearest(minCells: WorldAheadTracker().nearCells), closing: closing,
                      clear: r.nearest(minCells: 1) ?? WorldRows.range, seen: r.seen)
}
// Runs frames at 10 Hz with a map made `age` seconds before each frame.
func runMap(_ g: inout AlarmGate, risk: Double?, speed: Double?, d0: Double?, closing: Double = 0, age: Double = 0.3, seconds: Double = 1.5,
            _ map: (Double) -> WorldAhead?) -> [AlarmGateDecision] {
    (0...Int(seconds*10)).map { k in
        let t = Double(k)/10
        let o = d0.map { AlarmGateObject(id: 1, distance: $0-closing*t, lateral: 0, inPath: true, closingHint: nil) }
        return g.evaluate(AlarmGateInput(t: t, risk: risk, warnThreshold: W, dangerThreshold: D, egoSpeed: speed, object: o, pathKnown: true, world: map(t-age)))
    }
}
let silent = { (d: [AlarmGateDecision]) in d.allSatisfy { !$0.allowed } }
// Veto: the model warns, the corridor is clear to the whole range.
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.6, speed: 8, d0: 25) { ahead(t: $0) }
     expect(silent(d) && d.last!.reason == "world_clear" && d.last!.world == "clear", "map: clear corridor vetoes a warn (\(d.last!.reason))") }
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.95, speed: 8, d0: 25) { ahead(t: $0) }
     expect(silent(d) && d.last!.reason == "world_clear", "map: clear corridor vetoes a model danger too") }
// The same inputs without a map warn (the veto is what silenced them).
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.6, speed: 8, d0: 25) { _ in nil }
     expect(d.last!.level == .warn && d.last!.world == nil, "map off: as before") }
// Blocked within the distance for this speed: no veto. 8 m/s needs 20 m.
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.6, speed: 8, d0: 25) { ahead(t: $0, block: 18) }
     expect(d.last!.level == .warn && d.last!.world == "blocked", "map: blocked at 18 m, need 20 m: warn stays") }
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.6, speed: 8, d0: 25) { ahead(t: $0, block: 21) }
     expect(silent(d), "map: blocked only at 21 m, need 20 m: veto") }
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.6, speed: 3, d0: 25) { ahead(t: $0, block: 9) }
     expect(d.last!.level == .warn, "map: slow, blocked at 9 m < 10 m minimum: warn stays") }
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.6, speed: 8, d0: 25) { ahead(t: $0, block: 15, cells: 1) }
     expect(d.last!.level == .warn && d.last!.world == "blocked", "map: a single obstacle cell is enough to refuse the veto") }
// Fail open: faster than the map covers, unknown speed with something far, old map, unsure camera, one map, blind model.
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.6, speed: 15, d0: 25) { ahead(t: $0) }
     expect(d.last!.level == .warn && d.last!.world == "beyond_range", "map: 54 km/h needs 37 m: no veto") }
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.6, speed: 12, d0: 25) { ahead(t: $0) }
     expect(silent(d), "map: 12 m/s needs exactly the range: veto") }
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.6, speed: nil, d0: 25) { ahead(t: $0, block: 25) }
     expect(d.last!.level == .warn, "map: unknown speed needs the whole range") }
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.6, speed: 8, d0: 25, age: 1.5) { ahead(t: $0) }
     expect(d.last!.level == .warn && d.last!.world == "stale", "map: older than 1.2 s ignored") }
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.6, speed: 8, d0: 25, age: -2) { ahead(t: $0) }
     expect(d.last!.level == .warn && d.last!.world == "stale", "map: a map from the future (clock restarted) ignored") }
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.6, speed: 8, d0: 25) { ahead(t: $0, reliable: false) }
     expect(d.last!.level == .warn && d.last!.world == "camera_unsure", "map: camera geometry unsure: no veto") }
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.6, speed: 8, d0: 25) { ahead(t: $0, maps: 1) }
     expect(d.last!.level == .warn && d.last!.world == "few_maps", "map: one map cannot veto") }
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.6, speed: 8, d0: 25) { ahead(t: $0, seen: 3) }
     expect(d.last!.level == .warn && d.last!.world == "unseen", "map: model sees little of the corridor: no veto") }
// The tracker's own collision course (in path, TTC < 2.5 s) is never vetoed; the emergency is never vetoed.
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.95, speed: 8, d0: 20, closing: 10, seconds: 0.8) { ahead(t: $0) }
     expect(d.contains { $0.level == .danger }, "map: tracker TTC < 2.5 s in path overrides a clear map") }
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.6, speed: 12, d0: 12, closing: 11, seconds: 0.8) { ahead(t: $0) }
     expect(d.contains { $0.emergency && $0.level == .danger && $0.world == nil }, "map: geometric emergency ignores the map") }
// Confirm: model danger, no tracker TTC, blocked at 7 m and closing: danger instead of a downgrade.
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.95, speed: 8, d0: 25) { ahead(t: $0, block: 7, closing: 3) }
     expect(d.last!.level == .danger && d.last!.reason == "world_confirm", "map: close and closing confirms danger (\(d.last!.reason))")
     expect(!d[1].allowed, "map: confirm still obeys the hold") }
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.95, speed: 8, d0: nil) { ahead(t: $0, block: 7, closing: 3) }
     expect(d.last!.level == .danger, "map: confirm when the tracker has no object at all") }
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.6, speed: 8, d0: nil) { ahead(t: $0, block: 7, closing: 3) }
     expect(d.contains { $0.level == .warn } && !d.contains { $0.level == .danger }, "map: never raises a warn to danger (the model's own warn passes: no object is not clear)") }
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.1, speed: 8, d0: 25) { ahead(t: $0, block: 4, closing: 8) }
     expect(silent(d), "map: no model alarm, no map alarm") }
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.95, speed: 1, d0: nil) { ahead(t: $0, block: 4, closing: 3) }
     expect(silent(d) && d.last!.reason == "slow_speed", "map: rule 1 still applies") }
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.95, speed: 8, d0: 25) { ahead(t: $0, block: 12, closing: 5) }
     expect(!d.contains { $0.level == .danger }, "map: blocked at 12 m does not confirm") }
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.95, speed: 8, d0: 25) { ahead(t: $0, block: 7, closing: 1) }
     expect(!d.contains { $0.level == .danger }, "map: closing 1 m/s does not confirm") }
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.95, speed: 8, d0: 25) { ahead(t: $0, block: 7, closing: 3, reliable: false) }
     expect(!d.contains { $0.level == .danger }, "map: unsure camera does not confirm") }
// A vetoed frame during a running alarm: the alarm holds for the release time, then ends.
do { var g = AlarmGate()
     _ = runMap(&g, risk: 0.6, speed: 8, d0: 25, seconds: 1) { ahead(t: $0, block: 10) }
     let after = (11...22).map { k in g.evaluate(AlarmGateInput(t: Double(k)/10, risk: 0.6, warnThreshold: W, dangerThreshold: D, egoSpeed: 8, object: obj(25), pathKnown: true, world: ahead(t: Double(k)/10-0.2))) }
     expect(after[0].level == .warn && after.last!.level == .none, "map: veto ends a running alarm after the release time") }


// Review item 5: nothing found near the path is not "clear". A high model risk with nearest() == nil must alarm, with or without a map
// that is not positively clear. Only a reliable, multi-map, seen, clear corridor may veto it.
do { var g = AlarmGate(); let d = run(&g, seconds: 1.5, risk: 0.99, speed: 15, d0: nil)
     expect(d.last!.level == .danger, "item 5: danger risk, no object, no map: alarms") }
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.99, speed: 8, d0: nil) { ahead(t: $0, block: 15) }
     expect(d.last!.level == .danger, "item 5: no object, map blocked at 15 m: alarms") }
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.99, speed: 8, d0: nil) { ahead(t: $0, reliable: false) }
     expect(d.last!.level == .danger, "item 5: no object, map unreliable: alarms") }
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.99, speed: 8, d0: nil) { ahead(t: $0, seen: 2) }
     expect(d.last!.level == .danger, "item 5: no object, map saw little: alarms") }
do { var g = AlarmGate(); let d = runMap(&g, risk: 0.99, speed: 8, d0: nil) { ahead(t: $0) }
     expect(silent(d) && d.last!.reason == "world_clear", "item 5: no object, map positively clear + reliable + seen: the map may veto") }
expect(WorldGateSettings.defaultEnabled == false, "map gate defaults OFF")
print(failures == 0 ? "PASS: alarm gate (\(checks) checks)" : "FAILED: \(failures) of \(checks)")
exit(failures == 0 ? 0 : 1)
