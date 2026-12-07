import Foundation

// Lane departure decision, a line-by-line port of edge/ldw/departure.py (same thresholds, gates, hysteresis,
// lane-change heuristic and reason strings). Foundation only. Nothing here steers: the output is an LdwEvent for
// the alert engine, which decides whether anything is spoken.
// Coordinates: metres on the road at the car. leftM / rightM: distance from the car's centreline to the left / right
// line, positive while inside the lane. From LaneModel's centre fit (x = c0 + …, x to the right) and lane width w:
// left = w/2 − c0, right = w/2 + c0 (LaneFrame.fromCentreFit).

struct LdwConfig: Equatable {
    var vehicleHalfWidth = 0.9
    var cameraOffset = 0.0
    var minSpeedKmh = 60.0
    var requireSpeed = true
    var minConfidence = 0.5
    var markedHold = 0.5
    var earliestMargin = 0.5
    var tlcWarn = 1.0
    var minOutSpeed = 0.2
    var persist = 0.4
    var clearHysteresis = 0.2
    var rearmMargin = 0.3
    var rearm = 1.0
    var velocityWindow = 0.5
    var smoothing = 0.4
    var maxGap = 0.5
    var jumpFraction = 0.4
    var relocalisedHold = 1.0
    var laneChangeSpeed = 0.45
    var laneChangeHold = 4.0
    var widthRange = 2.4...4.8
    // App only (not in the Python port, false there for parity): a lane change with no turn signal known (phones never
    // know it) is warned once, at its start, then silenced for the rest of the change. The owner (14/11/2026): LDW must
    // be heard on "Chuyển làn trên cao tốc".
    var warnUnsignalledLaneChange = false

    // Python field names (edge/ldw/departure.py LdwConfig).
    var json: [String: Any] {
        ["vehicle_half_width_m": vehicleHalfWidth, "camera_offset_m": cameraOffset, "min_speed_kmh": minSpeedKmh, "require_speed": requireSpeed,
         "min_confidence": minConfidence, "marked_hold_s": markedHold, "earliest_margin_m": earliestMargin, "tlc_warn_s": tlcWarn,
         "min_out_speed_mps": minOutSpeed, "persist_s": persist, "clear_hysteresis_m": clearHysteresis, "rearm_margin_m": rearmMargin,
         "rearm_s": rearm, "velocity_window_s": velocityWindow, "smoothing": smoothing, "max_gap_s": maxGap, "jump_fraction": jumpFraction,
         "relocalised_hold_s": relocalisedHold, "lane_change_speed_mps": laneChangeSpeed, "lane_change_hold_s": laneChangeHold,
         "width_range_m": [widthRange.lowerBound, widthRange.upperBound]]
    }
}

struct LaneFrame {
    var t: Double
    var leftM: Double?
    var rightM: Double?
    var confidence: Double
    var leftMarked = true, rightMarked = true
    var leftDashed: Bool? = nil, rightDashed: Bool? = nil   // true dashed, false solid, nil unknown

    static func fromCentreFit(t: Double, c0: Double, width: Double, confidence: Double, leftMarked: Bool = true, rightMarked: Bool = true,
                              leftDashed: Bool? = nil, rightDashed: Bool? = nil) -> LaneFrame {
        LaneFrame(t: t, leftM: width/2-c0, rightM: width/2+c0, confidence: confidence, leftMarked: leftMarked, rightMarked: rightMarked,
                  leftDashed: leftDashed, rightDashed: rightDashed)
    }
}

struct LdwDecision {
    let t: Double
    let offset: Double?          // + right of the lane centre
    let lateralSpeed: Double?    // + to the right
    let width: Double?
    var margin: [String: Double] = [:]
    var tlc: [String: Double?] = [:]
    var warning: String? = nil   // side currently warned
    var onset = false
    var suppressed: [String: String] = [:]
    var event: LdwEvent? = nil
}

struct DepartureDetector {
    static let sides = ["left", "right"]
    let c: LdwConfig
    private struct Side { var triggeredSince: Double?; var active = false; var armed = true; var rearmSince: Double?; var lastMarked = -Double.infinity; var laneChangeUntil = -Double.infinity; var laneChangeWarned = false }
    private var hist: [(t: Double, v: Double)] = []
    private var sideState: [String: Side] = ["left": Side(), "right": Side()]
    private var lastT: Double?
    private var lastOffset: Double?
    private var smooth: (offset: Double, width: Double)?
    private var relocalisedAt = -Double.infinity
    private(set) var laneSwitches = 0

    init(config: LdwConfig = LdwConfig()) { c = config }

    mutating func reset() { self = DepartureDetector(config: c) }

    static func slope(_ s: [(t: Double, v: Double)]) -> Double? {
        let n = Double(s.count)
        guard s.count >= 3 else { return nil }
        let mt = s.reduce(0) { $0+$1.t }/n, mv = s.reduce(0) { $0+$1.v }/n
        let den = s.reduce(0) { $0+($1.t-mt)*($1.t-mt) }
        guard den > 1e-9 else { return nil }
        return s.reduce(0) { $0+($1.t-mt)*($1.v-mv) }/den
    }

    // indicator: "left", "right", "off", or nil when the car does not report it (phones: always nil).
    mutating func update(_ f: LaneFrame, speedKmh: Double?, indicator: String? = nil) -> LdwDecision {
        if let last = lastT, f.t-last > c.maxGap || f.t < last { hist.removeAll(); lastOffset = nil }
        lastT = f.t
        if f.leftMarked { sideState["left"]!.lastMarked = f.t }
        if f.rightMarked { sideState["right"]!.lastMarked = f.t }
        guard let lm = f.leftM, let rm = f.rightM, lm.isFinite, rm.isFinite else { return quiet(f.t, nil, nil, nil, "no_lane") }
        var left = lm+c.cameraOffset, right = rm-c.cameraOffset
        var width = left+right
        guard c.widthRange.contains(width) else { return quiet(f.t, nil, nil, width, "bad_width") }
        var offset = (left-right)/2
        if let lo = lastOffset, abs(offset-lo) > c.jumpFraction*width {
            hist.removeAll(); relocalisedAt = f.t; laneSwitches += 1
            for s in Self.sides { sideState[s]!.active = false; sideState[s]!.triggeredSince = nil; sideState[s]!.armed = true; sideState[s]!.rearmSince = nil; sideState[s]!.laneChangeUntil = -.infinity }
        }
        lastOffset = offset
        if smooth == nil || hist.isEmpty { smooth = (offset, width) }
        else { let k = c.smoothing; smooth = (smooth!.offset+k*(offset-smooth!.offset), smooth!.width+k*(width-smooth!.width)) }
        offset = smooth!.offset; width = smooth!.width
        left = width/2+offset; right = width/2-offset
        hist.append((f.t, offset))
        while let first = hist.first, first.t < f.t-c.velocityWindow { hist.removeFirst() }
        let v = Self.slope(hist)

        let margins = ["left": left-c.vehicleHalfWidth, "right": right-c.vehicleHalfWidth]
        var tlcs: [String: Double?] = [:]
        var suppressed: [String: String] = [:]
        var warning: String?, onset = false
        for s in Self.sides {
            var side = sideState[s]!
            defer { sideState[s] = side }
            let m = margins[s]!
            let vOut = v.map { s == "left" ? -$0 : $0 }
            var tlc: Double?
            if let vo = vOut, vo > 0 { tlc = m <= 0 ? 0 : m/vo }
            tlcs[s] = tlc
            let movingOut = vOut.map { $0 >= c.minOutSpeed } ?? false
            let trigger = movingOut && (m <= 0 || (m <= c.earliestMargin && tlc != nil && tlc! <= c.tlcWarn))
            if !side.armed && !side.active {
                if m >= c.rearmMargin {
                    side.rearmSince = side.rearmSince ?? f.t
                    if f.t-side.rearmSince! >= c.rearm { side.armed = true; side.rearmSince = nil }
                } else { side.rearmSince = nil }
            }
            if side.active {
                let back = vOut.map { $0 < 0 } ?? false
                if back || m > c.earliestMargin+c.clearHysteresis || (!trigger && m > 0) { side.active = false; side.triggeredSince = nil }
                else { warning = s; continue }
            }
            if !trigger { side.triggeredSince = nil; continue }
            let reason = gate(f, s, &side, speedKmh, indicator, vOut ?? 0)
            if !reason.isEmpty { suppressed[s] = reason; side.triggeredSince = nil; continue }
            side.triggeredSince = side.triggeredSince ?? f.t
            if f.t-side.triggeredSince! >= c.persist && warning == nil {
                side.active = true; side.armed = false; onset = true; warning = s
                if f.t < side.laneChangeUntil { side.laneChangeWarned = true } // the one warning of this lane change
            }
        }
        var event: LdwEvent?
        if let w = warning {
            event = LdwEvent(t: f.t, confidence: f.confidence, side: w, offset: (offset < 0) == (w == "left") ? abs(offset) : 0,
                             indicatorOn: indicator == w, indicatorUnknown: indicator == nil)
        }
        return LdwDecision(t: f.t, offset: offset, lateralSpeed: v, width: width, margin: margins, tlc: tlcs, warning: warning, onset: onset, suppressed: suppressed, event: event)
    }

    private func gate(_ f: LaneFrame, _ s: String, _ side: inout Side, _ speed: Double?, _ indicator: String?, _ vOut: Double) -> String {
        if (speed == nil && c.requireSpeed) || (speed != nil && speed! < c.minSpeedKmh) { return "speed" }
        if f.confidence < c.minConfidence { return "confidence" }
        if f.t-side.lastMarked > c.markedHold { return "unmarked" }
        if indicator == s { return "indicator" }
        if f.t-relocalisedAt < c.relocalisedHold { return "relocalised" }
        if !side.armed { return "not_rearmed" }
        let warnOnce = c.warnUnsignalledLaneChange && indicator == nil
        if f.t < side.laneChangeUntil { return warnOnce && !side.laneChangeWarned ? "" : "lane_change" }
        let dashed = s == "left" ? f.leftDashed : f.rightDashed
        if dashed != false && vOut >= c.laneChangeSpeed {
            side.laneChangeUntil = f.t+c.laneChangeHold; side.laneChangeWarned = false
            return warnOnce ? "" : "lane_change"
        }
        return ""
    }

    private mutating func quiet(_ t: Double, _ offset: Double?, _ v: Double?, _ width: Double?, _ reason: String) -> LdwDecision {
        for s in Self.sides { sideState[s]!.active = false; sideState[s]!.triggeredSince = nil }
        return LdwDecision(t: t, offset: offset, lateralSpeed: v, width: width, suppressed: ["both": reason])
    }
}
