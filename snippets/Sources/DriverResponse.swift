import Foundation

// Acceleration-gated learned collision warning. Foundation only (tested in ios/tests/driver).
//
// The owner's rule (14/11/2026): the learned model's collision alert is given only when the model is confident AND
// we are accelerating: risk >= 0.90 ("Ngưỡng tin cậy cảnh báo") AND our acceleration > +0.8 m/s^2 ("Ngưỡng gia tốc
// cảnh báo"); both engineer-editable. Risk 0.90 ... 0.971: WARNING (amber); risk >= 0.971: DANGER (red). Slowing down,
// holding speed, or acceleration unknown ("--"): no learned-model alert at all (the rule is literal). The TTC rule's
// safety net (lead TTC <= 1.2 s: DANGER) is not gated, and the anti-fatigue limits apply as before. There is no pedal
// signal on a phone: the acceleration is the slope of our speed (GPS, else openpilot's estimate).
//
// Acceleration: least-squares slope of the speed over a window. Windows from the device recordings (14/11/2026,
// iPhone 15 Pro, openpilot's estimate already low-passed by SpeedEstimateFilter, tau 1 s): on a steady highway the
// slope's spread (std) was 0.81 m/s^2 over 1 s, 0.51 over 1.5 s, 0.36 over 2 s, 0.27 over 3 s. 2 s is used for the
// estimate, 3 s for GPS (about one fix a second). The states below are shown to the engineer only.

enum DriverState: String {
    case accelerating   // ACCELERATING / HOLDING: a above the easing threshold (or not clearly below it)
    case easing         // off the accelerator or light braking
    case braking        // braking
    case unknown        // no trustworthy speed
    var vi: String { switch self { case .accelerating: "giữ ga / tăng tốc"; case .easing: "nhả ga"; case .braking: "đang phanh"; case .unknown: "không rõ" } }
}

struct DriverResponseConfig: Equatable {
    var enabled = true             // Settings "Cảnh báo theo gia tốc": off = the learned model alerts on its risk alone
    var gateAccel = 0.8            // m/s^2: the learned alert needs our acceleration above this
    var clauseUnknown = true       // A: acceleration unknown opens the gate (only before it was ever known in this run)
    var clauseVeryHigh = true      // B: risk >= danger opens it
    var clauseClosing = true       // C: an object closing with TTC < "TTC đồng thuận" opens it
    var easingBelow = -0.5         // m/s^2 (state shown to the engineer)
    var brakingBelow = -2.0        // m/s^2
    var hold = 0.6                 // s a new deceleration state must hold before it is claimed
    var windowEstimate = 2.0       // s, slope window for the camera estimate
    var windowGps = 3.0            // s, slope window for GPS (about 1 fix a second: at least 3 fixes per slope)
    var noiseEstimate = 0.7        // m/s^2, the estimate's slope noise width: about 2 std of the measured 0.36 (steady highway, 2 s window)
    var noiseGps = 0.15            // m/s^2
    var holdBand = 0.3             // m/s^2: |a| within it is "holding speed" (neutral tint)
}

struct AccelEstimate: Equatable {
    var a: Double?                 // m/s^2, + speeding up
    var noise: Double              // noise width used for the evidence test
    var confidence: Double         // 0...1: how much of the window has samples
    var state: DriverState

    // The value the speed line shows: nil when unknown or too unsure to act on (the policy's own bar, 0.6).
    var shown: Double? { guard let a, state != .unknown, confidence >= 0.6 else { return nil }; return a }
}

// The line under the distance: "52 km/h · +0.8 m/s²" (GPS), "≈ 48 km/h · −2.1 m/s²" (estimate or simulated: the
// acceleration comes from the same speed, so it sits behind the same "≈"), "-- km/h · -- m/s²". True minus sign.
enum SpeedLine {
    static func text(kmh: Double?, approx: Bool, accel: Double?) -> String {
        let speed = kmh.map { (approx ? "≈ " : "")+"\(Int($0.rounded())) km/h" } ?? "-- km/h"
        return speed+" · "+accelText(accel)
    }
    static func accelText(_ a: Double?) -> String {
        guard let a else { return "-- m/s²" }
        let r = (a*10).rounded()/10
        if r == 0 { return "0.0 m/s²" }
        return (r > 0 ? "+" : "\u{2212}")+String(format: "%.1f", abs(r))+" m/s²"
    }
    // Subtle tint: 0 neutral (|a| < 0.3, the holding band), -1 cool (braking), +1 warm (speeding up).
    static func tint(_ a: Double?, holdBand: Double = 0.3) -> Int {
        guard let a, abs(a) >= holdBand else { return 0 }
        return a < 0 ? -1 : 1
    }
}

struct AccelEstimator {
    var config = DriverResponseConfig()
    private var samples: [(t: Double, v: Double)] = []
    private var origin: SpeedOrigin = .unknown
    private(set) var state: DriverState = .unknown
    private var candidate: DriverState = .unknown
    private var candidateSince = 0.0

    init(config: DriverResponseConfig = DriverResponseConfig()) { self.config = config }

    // One frame: speed in m/s (nil when unknown) and where it comes from.
    mutating func update(t: Double, speed: Double?, origin o: SpeedOrigin) -> AccelEstimate {
        if let last = samples.last, t < last.t { samples = [] } // a new run
        if o != origin { samples = []; origin = o }               // never mix sources in one slope
        guard let v = speed, v.isFinite, o != .unknown else {
            samples = []; state = .unknown; candidate = .unknown
            return AccelEstimate(a: nil, noise: 0, confidence: 0, state: .unknown)
        }
        let window = o == .gps ? config.windowGps : config.windowEstimate
        let noise = o == .gps ? config.noiseGps : o == .simulated ? 0.01 : config.noiseEstimate
        samples.append((t, v))
        samples.removeAll { t-$0.t > window }
        let span = (samples.last?.t ?? t)-(samples.first?.t ?? t)
        let confidence = min(1, span/window)
        guard samples.count >= 4, confidence >= 0.6 else {
            state = .unknown; candidate = .unknown
            return AccelEstimate(a: nil, noise: noise, confidence: confidence, state: .unknown)
        }
        let n = Double(samples.count)
        let mt = samples.map(\.t).reduce(0, +)/n, mv = samples.map(\.v).reduce(0, +)/n
        let sxx = samples.map { ($0.t-mt)*($0.t-mt) }.reduce(0, +)
        let a = sxx > 0 ? samples.map { ($0.t-mt)*($0.v-mv) }.reduce(0, +)/sxx : 0
        // Strong evidence only: past the threshold by one noise width (asymmetric: slowing must be clear).
        let now: DriverState = a <= config.brakingBelow-noise ? .braking : a <= config.easingBelow-noise ? .easing : .accelerating
        if now != candidate { candidate = now; candidateSince = t }
        let rank: [DriverState: Int] = [.unknown: 0, .accelerating: 1, .easing: 2, .braking: 3]
        // Toward more deceleration: after `hold`. Back toward accelerating (warn more): at once.
        if candidate == state { }
        else if rank[candidate]! < rank[state]! || state == .unknown && candidate == .accelerating { state = candidate }
        else if t-candidateSince >= config.hold { state = candidate }
        if state == .unknown { state = .accelerating }
        return AccelEstimate(a: a, noise: noise, confidence: confidence, state: state)
    }

    mutating func reset() { samples = []; state = .unknown; candidate = .unknown }
}

// The gate on the learned model's collision alert. `risk` is the learned risk this frame, `accel` our acceleration
// (AccelEstimate.shown: nil when unknown or too unsure). Returns the level to announce (nil: none) and why.
enum LearnedGate {
    // Which clause opened the gate (or why it stayed closed). The owner's rule (14/11/2026, "All A B and C"): with the
    // model confident (risk >= 0.90), the alert is given when ANY of
    //   accelerating   : our acceleration > +0.8 m/s^2
    //   unknown        : A, the acceleration is unknown ("--", the speed warm-up included): confidence alone
    //   very_high_risk : B, risk >= 0.971 (the danger point): overrides the acceleration gate
    //   closing_object : C, any tracked object closing on us with TTC < 3.0 s ("TTC đồng thuận"), or on a collision course
    // Otherwise (acceleration known and <= +0.8, risk < 0.971, nothing closing): closed.
    enum Reason: String { case accelerating, unknown, veryHighRisk = "very_high_risk", closingObject = "closing_object",
                               belowConfidence = "below_confidence", closed, off }
    // 14/11/2026 (the owner: "it still warns all the time"): clause A only while the acceleration has never been known
    // in this run (the start-up window: speed warm-up and slope window filling; `accelEverKnown` false), each clause
    // has its own switch (A, B, C), and C's TTC default is 1.5 s.
    static func level(risk: Double, accel: Double?, confidence: Double, danger: Double, gateAccel: Double, enabled: Bool = true,
                      closingObject: Bool = false, accelEverKnown: Bool = false,
                      allowUnknown: Bool = true, allowVeryHigh: Bool = true, allowClosing: Bool = true) -> (severity: AlertSeverity?, reason: Reason) {
        guard risk.isFinite, risk >= confidence else { return (nil, .belowConfidence) }
        let sev: AlertSeverity = risk >= danger ? .danger : .warning
        guard enabled else { return (sev, .off) }
        if let a = accel, a.isFinite, a > gateAccel { return (sev, .accelerating) }
        if allowUnknown && (accel == nil || !accel!.isFinite) && !accelEverKnown { return (sev, .unknown) }
        if allowVeryHigh && risk >= danger { return (sev, .veryHighRisk) }
        if allowClosing && closingObject { return (sev, .closingObject) }
        return (nil, .closed)
    }
}
