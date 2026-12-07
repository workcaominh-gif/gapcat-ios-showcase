import Foundation

// "Bản đồ 3D": what the screen draws from one occupancy prediction. Same rules as the web demo (webui/world3d.html,
// eval/fcw/wm_nexar/demo_gen.py), so the numbers mean the same thing:
//   grid 200 x 200 x 16 cells of 0.5 m, x to the right, y forward, cell id = (x*200 + y)*16 + z;
//   corridor = cells whose centre is within 2 m left/right; per distance band, the share of floor cells that have an
//   obstacle class at any height. Floor cells the camera cannot see count as free (as in the demo).

struct WorldFrame {
    var occupied: [UInt32]     // cell id | class << 24, classes 1...16
    var topView: [UInt8]       // TopView.width x TopView.height, class of the highest occupied cell (0 = none)
    var corridor: [Double]     // share blocked, one per WorldMapMath.bands
    var rows = WorldRows()     // the corridor row by row, for the alarm gate (WorldCorridor.swift)
}

enum WorldMapMath {
    static let nx = 200, ny = 200, nz = 16
    static let cell = 0.5
    static let obstacleClasses: Set<UInt8> = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 15, 16]
    static let bands: [(from: Double, to: Double)] = [(0, 5), (5, 10), (10, 20), (20, 30)]
    static let corridorHalf = 2.0

    /// The top view covers x -20...20 m and y 0...40 m ahead, one pixel per floor cell, far at the top.
    enum TopView {
        static let width = 80, height = 80
        static let firstX = 60, firstY = 100          // grid indices of x = -20 m and y = 0 m
    }

    static func centre(_ index: Int) -> Double { (Double(index) + 0.5) * cell - 50 }

    /// `classes[i]` is the predicted class of grid cell `cells[i]` (the cells inside the camera wedge).
    static func frame(classes: [UInt8], cells: [UInt32]) -> WorldFrame {
        precondition(classes.count == cells.count)
        var occupied: [UInt32] = []
        occupied.reserveCapacity(16_000)
        var topHeight = [Int8](repeating: -1, count: TopView.width * TopView.height)
        var topView = [UInt8](repeating: 0, count: TopView.width * TopView.height)
        var blocked = [Bool](repeating: false, count: nx * ny)
        var any = [Bool](repeating: false, count: nx * ny)
        for (i, id) in cells.enumerated() {
            let c = classes[i]
            if c == 0 || c > 16 { continue }
            occupied.append(id | UInt32(c) << 24)
            let x = Int(id) / (ny * nz), y = (Int(id) / nz) % ny, z = Int(id) % nz
            any[x * ny + y] = true
            if obstacleClasses.contains(c) { blocked[x * ny + y] = true }
            let u = x - TopView.firstX, v = y - TopView.firstY
            if u >= 0 && u < TopView.width && v >= 0 && v < TopView.height {
                let p = (TopView.height - 1 - v) * TopView.width + u
                if Int8(z) > topHeight[p] { topHeight[p] = Int8(z); topView[p] = c }
            }
        }
        let columns = (0..<nx).filter { abs(centre($0)) <= corridorHalf }
        let corridor = bands.map { band -> Double in
            let rows = (0..<ny).filter { centre($0) >= band.from && centre($0) < band.to }
            var n = 0
            for x in columns { for y in rows where blocked[x * ny + y] { n += 1 } }
            return Double(n) / Double(columns.count * rows.count)
        }
        var ahead = WorldRows()
        let first = ny / 2                                    // y index of the row that starts at 0 m
        for r in 0..<WorldRows.count {
            for x in columns {
                if blocked[x * ny + first + r] { ahead.blocked[r] += 1 }
                if any[x * ny + first + r] { ahead.seen[r] += 1 }
            }
        }
        return WorldFrame(occupied: occupied, topView: topView, corridor: corridor, rows: ahead)
    }
}

/// Assumed geometry of the camera that recorded a clip. Nobody calibrated these cameras: starting values were read off
/// sample frames (Quận 1 and Vũng Tàu as in worldmodel_v0/front/demo_vn.py); the screen lets the driver change them.
struct WorldCamera: Equatable, Codable {
    var hfov: Double         // horizontal field of view, degrees
    var horizon: Double      // horizon row as a fraction of the picture height
    var height: Double = 1.5 // metres above the road

    static let bundled: [String: WorldCamera] = [
        "long-hcm-q1-tanbinh.mp4": .init(hfov: 71.6, horizon: 0.55),
        "long-hcm-vungtau.mp4": .init(hfov: 90, horizon: 0.60),
        "long-mocbai-hcm.mp4": .init(hfov: 90, horizon: 0.71),
        "vn-highway-signs.mp4": .init(hfov: 90, horizon: 0.60),
        "vn-lane-change.mp4": .init(hfov: 90, horizon: 0.60),
        "vn-city-motorbikes.mp4": .init(hfov: 90, horizon: 0.60),
        "vn-night-city.mp4": .init(hfov: 90, horizon: 0.60),
        "ride-night-junction.mp4": .init(hfov: 110, horizon: 0.35),
        "nexar-00132.mp4": .init(hfov: 71.6, horizon: 0.60),
        "nexar-00546.mp4": .init(hfov: 71.6, horizon: 0.55),
        "nexar-01969.mp4": .init(hfov: 71.6, horizon: 0.30),
    ]

    static func start(fileName: String, portrait: Bool) -> WorldCamera {
        bundled[fileName] ?? (portrait ? .init(hfov: 50, horizon: 0.5) : .init(hfov: 75, horizon: 0.55))
    }
}
