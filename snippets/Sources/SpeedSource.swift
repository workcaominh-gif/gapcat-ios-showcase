import Foundation

// Our speed for every rule that needs it (safe distance, LDW minimum speed, over the limit, FCW minimum speed, HUD).
// Foundation only (tested in ios/tests/speed). Order:
//   1. simulated  : a library clip or a replay with --replay-speed (a video has no GPS): the value the user chose.
//   2. GPS        : a fix no older than `gpsMaxAge` with horizontal accuracy within `gpsMaxAccuracyM`.
//   3. estimate   : openpilot's vision model (pose output, forward velocity), smoothed by SpeedEstimateFilter.
//   4. unknown    : rules that need speed treat it as unknown (never as standing still).
// The HUD always says which one is in use ("GPS", "ước lượng", "giả lập"), so an estimate is never mistaken for a
// measured speed.

enum SpeedSourceMode: String, CaseIterable {
    case auto, gpsOnly, estimateOnly
    var vi: String { switch self { case .auto: "Tự động (GPS, nếu mất thì ước lượng)"; case .gpsOnly: "Chỉ GPS"; case .estimateOnly: "Ước lượng từ camera" } }
}

enum SpeedOrigin: String {
    case gps, estimate, simulated, unknown
    var vi: String { switch self { case .gps: "GPS"; case .estimate: "ước lượng"; case .simulated: "đặt tay"; case .unknown: "không rõ" } }
}

struct GpsSpeed: Equatable {
    var kmh: Double
    var horizontalAccuracyM: Double
    var age: Double            // seconds since the fix
}

struct SpeedChoice: Equatable {
    let kmh: Double?
    let origin: SpeedOrigin
    var hud: String { kmh.map { "\(Int($0.rounded())) km/h · \(origin.vi)" } ?? "Tốc độ: không rõ" }
}

enum SpeedSelector {
    static let gpsMaxAge = 3.0, gpsMaxAccuracyM = 50.0

    static func gpsValid(_ g: GpsSpeed?) -> Bool {
        guard let g, g.kmh.isFinite, g.kmh >= 0, g.age >= 0, g.age <= gpsMaxAge else { return false }
        return g.horizontalAccuracyM >= 0 && g.horizontalAccuracyM <= gpsMaxAccuracyM
    }

    // Physics guard (2/12): with a GPS fix from the last `boundMaxAge` s (speed v km/h, age a s), the camera estimate is
    // only believed up to v + 14.4·a + 10 km/h (4 m/s² of acceleration since that fix, plus 10 km/h slack). Above it the
    // speed is unknown, so a parked car with stale GPS never reads "124 km/h" and arms speed-based alerts.
    static let boundMaxAge = 10.0, boundAccelKmhPerS = 14.4, boundSlackKmh = 10.0
    static func estimatePlausible(_ estimateKmh: Double, lastGps: GpsSpeed?) -> Bool {
        guard let g = lastGps, g.kmh.isFinite, g.kmh >= 0, g.age.isFinite, g.age >= 0, g.age <= boundMaxAge else { return true }
        return estimateKmh <= g.kmh + boundAccelKmhPerS * g.age + boundSlackKmh
    }

    // mode (Settings "Nguồn tốc độ"): auto = GPS, else the estimate; gpsOnly = never the estimate; estimateOnly = never GPS.
    static func choose(simulatedKmh: Double?, gps: GpsSpeed?, estimateKmh: Double?, mode: SpeedSourceMode = .auto) -> SpeedChoice {
        if let s = simulatedKmh, s.isFinite { return SpeedChoice(kmh: min(SpeedEstimateFilter.maxKmh, max(0, s)), origin: .simulated) }
        if mode != .estimateOnly, gpsValid(gps) { return SpeedChoice(kmh: gps!.kmh, origin: .gps) }
        if mode != .gpsOnly, let e = estimateKmh, e.isFinite, estimatePlausible(e, lastGps: gps) { return SpeedChoice(kmh: e, origin: .estimate) }
        return SpeedChoice(kmh: nil, origin: .unknown)
    }
}

// The vision model's raw speed is noisy frame to frame (and wrong for a few frames after a cut or a stop): clamp to
// 0..200 km/h, reject readings the model itself is unsure of, low-pass, hold the last value briefly on dropouts.
struct SpeedEstimateFilter {
    static let maxKmh = 200.0
    var tau = 1.0              // s, low-pass time constant
    var hold = 1.5             // s, the last value is kept this long without a usable reading
    var maxStdKmh = 20.0       // a reading whose model std is above this is not used
    // openpilot's model starts from an empty temporal state: on the phone its speed climbs from about 0 to the true
    // value over the first 3.5-4 s of a clip or camera start (a highway clip read 34, 64, 83, 101 km/h at 0.4, 1.1, 2.2,
    // 3.3 s). Nothing is reported until `warmup` s after the first reading, so neither the speed nor the acceleration
    // taken from it shows that ramp.
    var warmup = 4.0
    private(set) var firstT: Double?
    private(set) var value: Double?
    private(set) var lastT: Double?
    private(set) var lastAccepted: Double?
    private(set) var rejected = 0

    init(tau: Double = 1.0, hold: Double = 1.5, maxStdKmh: Double = 20.0, warmup: Double = 4.0) { self.tau = tau; self.hold = hold; self.maxStdKmh = maxStdKmh; self.warmup = warmup }

    // One reading (km/h) at time t with the model's std (km/h, nil if unknown). Returns the smoothed speed, or nil
    // when there has been no usable reading for longer than `hold`.
    mutating func update(t: Double, kmh: Double?, stdKmh: Double? = nil) -> Double? {
        if let last = lastT, t < last { reset() } // time went backwards: a new run
        lastT = t
        if firstT == nil, kmh != nil { firstT = t }
        if let raw = kmh, raw.isFinite, (stdKmh.map { $0.isFinite && $0 <= maxStdKmh } ?? true) {
            let x = min(Self.maxKmh, max(0, raw))
            if let v = value, let la = lastAccepted {
                let a = 1-exp(-max(0, t-la)/tau)
                value = v+(x-v)*a
            } else { value = x }
            lastAccepted = t
        } else if kmh != nil { rejected += 1 }
        return current(t)
    }

    func current(_ t: Double) -> Double? {
        guard let v = value, let la = lastAccepted, t-la <= hold, let f = firstT, t-f >= warmup else { return nil }
        return v
    }

    mutating func reset() { value = nil; lastT = nil; lastAccepted = nil; firstT = nil }
}
