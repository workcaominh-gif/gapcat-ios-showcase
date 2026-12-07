import Foundation

// What the 3-D map says about the road straight ahead, as numbers the alarm gate (AlarmGate.swift) can use: the same
// +-2 m corridor as the map screen and its demo, one row per 0.5 m out to 30 m. Pure and deterministic (time comes in),
// unit-tested in ios/tests/worldmap.

/// One map's corridor, nearest row first: how many of the row's 8 floor cells hold an obstacle, and how many hold
/// anything at all (road included: whether the model "sees" that stretch).
struct WorldRows: Equatable {
    static let range = 30.0, size = 0.5, count = 60, cells = 8
    var blocked = [UInt8](repeating: 0, count: WorldRows.count)
    var seen = [UInt8](repeating: 0, count: WorldRows.count)

    /// Distance (m, the near edge of the row) of the first row with at least `minCells` obstacle cells; nil: none in range.
    func nearest(minCells: Int) -> Double? { blocked.firstIndex { Int($0) >= minCells }.map { Double($0) * WorldRows.size } }
}

/// The newest map together with the second or so before it.
struct WorldAhead: Equatable {
    var time: Double               // capture time of the picture of the newest map
    var maps: Int                  // maps in the window (the newest included)
    var reliable: Bool             // every map in the window was made with a trusted camera geometry
    var shares: [Double]           // newest map: blocked share per band 0-5 / 5-10 / 10-20 / 20-30 m
    var nearest: Double?           // newest map: nearest row half blocked, 4+ of 8 cells (nil: none within range)
    var closing: Double?           // m/s the nearest blocked row came closer over the window (> 0: closer)
    var clear: Double              // m: no obstacle cell at all nearer than this in ANY map of the window
    var seen: [UInt8]              // per row, the smallest number of cells seen in any map of the window

    /// Share of the corridor floor between `from` and `to` metres that every map of the window saw something in.
    func seenShare(from: Double, to: Double) -> Double {
        let a = max(0, Int((from / WorldRows.size).rounded(.down)))
        let b = min(WorldRows.count, Int((to / WorldRows.size).rounded(.up)))
        guard b > a else { return 0 }
        return Double(seen[a..<b].reduce(0) { $0 + Int($1) }) / Double((b - a) * WorldRows.cells)
    }
}

struct WorldAheadTracker {
    var window = 1.2               // s of maps taken together
    var minSpan = 0.4              // s: shortest history that gives a closing speed
    var nearCells = 4              // obstacle cells that make a row "blocked" for the nearest distance: half the width
                                   // (2 confirmed on 36 % of crash and 28 % of normal test clips, 4 on 30 % and 19 %)
    var maxClosing = 25.0          // m/s: a faster "approach" is a different thing appearing, not the same one coming
    private var history: [(t: Double, rows: WorldRows, reliable: Bool)] = []

    mutating func reset() { history = [] }

    mutating func add(t: Double, rows: WorldRows, shares: [Double], reliable: Bool) -> WorldAhead {
        if let last = history.last, t < last.t { history = [] }          // time started again (replay, seek)
        history.append((t, rows, reliable))
        history.removeAll { t - $0.t > window }
        let nearest = rows.nearest(minCells: nearCells)
        var closing: Double?
        if let now = nearest, let old = history.first(where: { t - $0.t >= minSpan && $0.rows.nearest(minCells: nearCells) != nil }),
           let before = old.rows.nearest(minCells: nearCells) {
            let v = (before - now) / (t - old.t)
            if abs(v) <= maxClosing { closing = v }
        }
        var seen = rows.seen
        for h in history { for i in 0..<WorldRows.count { seen[i] = min(seen[i], h.rows.seen[i]) } }
        let clear = history.map { $0.rows.nearest(minCells: 1) ?? WorldRows.range }.min() ?? 0
        return WorldAhead(time: t, maps: history.count, reliable: history.allSatisfy { $0.reliable }, shares: shares,
                          nearest: nearest, closing: closing, clear: clear, seen: seen)
    }
}
