import Foundation

// Minimum gap to the vehicle ahead by speed, Vietnam Thông tư 38/2024/TT-BGTVT
// Article 11 (in force from 1/1/2025), for a dry, straight, clear road:
//   v = 60 km/h: 35 m · 60 < v ≤ 80: 55 m · 80 < v ≤ 100: 70 m · 100 < v ≤ 120: 100 m.
// Below 60 km/h the rule sets no number (keep a gap suited to traffic), so no gap
// is required and the speed warning stays silent. Rain, fog or curves need more.
enum SafeGap {
    // `range` labels the distance-warning choices; `reference` is the regulation's wording.
    struct Row: Hashable { let meters: Double; let range: String; let reference: String }
    static let table = [
        Row(meters: 35, range: "60 km/h", reference: "60 km/h"),
        Row(meters: 55, range: "60 - 80 km/h", reference: "Over 60, up to 80 km/h"),
        Row(meters: 70, range: "80 - 100 km/h", reference: "Over 80, up to 100 km/h"),
        Row(meters: 100, range: "100 - 120 km/h", reference: "Over 100, up to 120 km/h")]
    static let minimumSpeed = 60.0
    static func meters(speedKmh v: Double) -> Double? {
        guard v.isFinite, v >= minimumSpeed else { return nil }
        switch v {
        case ...60: return 35
        case ...80: return 55
        case ...100: return 70
        default: return 100
        }
    }
}

// Decides when the gap to the target is too short and when to sound the alarm.
// A violation must persist 0.3 s (box flicker) before it shows or rings; the
// alarm then repeats every 3 s while it lasts.
struct WarningMonitor {
    struct Rules {
        var distanceEnabled = false
        var distanceMeters = 15.0
        var speedEnabled = false
        var collisionEnabled = false
        var collisionSeconds = WarningMonitor.defaultCollisionSeconds
    }
    enum Reason: Equatable {
        case distance(limit: Double)
        case speed(limit: Double, speedKmh: Double)
        case collision(ttc: Double) // Forward collision warning: seconds to impact at the current closing rate.
        var limit: Double {
            switch self { case .distance(let l): return l; case .speed(let l, _): return l; case .collision(let t): return t }
        }
        // Most urgent first: what is spoken or shown when several apply (WarningDirector).
        var priority: Int {
            switch self { case .collision: return 3; case .distance(let l): return l <= WarningMonitor.closeAlarm ? 2 : 1; case .speed: return 1 }
        }
    }
    static let defaultCollisionSeconds = 2.5
    static let collisionRange = 1.5...4.0   // The engineer's threshold slider.
    static let collisionMinimumSpeed = 10.0 // km/h: below this (a queue creeping forward) a short TTC is not a danger.
    // The fixed "under 2 m" alarm was removed 2/12/2026 (the owner): no alert from distance < 2 m on its own. The value
    // stays only as the boundary for old wording/priorities of a .distance reason with a limit this small.
    static let closeAlarm = 2.0
    static let confirm = 0.3
    static let repeatInterval = 3.0
    private var since: Double?
    private var lastRing = -Double.infinity

    mutating func reset() { since = nil; lastRing = -Double.infinity }

    // `active` is the confirmed violation (for display); `ring` says to play now.
    // Following-distance reminders only (the driver's fixed distance, the VN speed-based gap). Since 2/12/2026 no TTC
    // collision reason and no fixed 2 m alarm: the collision warning comes from the learned model alone (AlertPipeline).
    // Warn only: this decides a sound and a message, never a brake or steering command.
    mutating func update(distance: Double?, speedKmh: Double?, rules: Rules, now: Double) -> (active: Reason?, ring: Bool) {
        var reason: Reason?
        if let d = distance, d.isFinite {
            if rules.distanceEnabled, d < rules.distanceMeters {
                reason = .distance(limit: rules.distanceMeters)
            } else if rules.speedEnabled, let v = speedKmh, let gap = SafeGap.meters(speedKmh: v), d < gap {
                reason = .speed(limit: gap, speedKmh: v)
            }
        }
        guard let reason else { since = nil; return (nil, false) }
        let start = since ?? now
        since = start
        guard now-start >= Self.confirm else { return (nil, false) }
        let ring = now-lastRing >= Self.repeatInterval
        if ring { lastRing = now }
        return (reason, ring)
    }
}

// Time to collision with the car ahead, from how fast its box grows in the picture:
// box height h ∝ 1/distance, so TTC = h / (dh/dt) = 1 / slope of log(h) over time.
// No focal length, camera height or vehicle size is needed (an uncalibrated dashcam works).
// The slope is a least-squares fit over the last `window` seconds of one tracked vehicle;
// a new vehicle ahead starts a new fit. (Python reference: fcw/ttc.py.)
struct TTCEstimator {
    static let window = 0.6, minimumSpan = 0.3, minimumSamples = 4
    private var track: Int?
    private var samples: [(t: Double, logH: Double)] = []

    mutating func reset() { track = nil; samples.removeAll() }

    // Once per processed frame: the chosen car ahead's tracker identity and box height (pixels), nil when
    // there is none this frame (a missed detection keeps the history; it ages out by itself).
    // Returns nil = not known yet, .infinity = not closing, else seconds.
    mutating func update(track id: Int?, boxHeight: Double?, now: Double) -> Double? {
        if let id, id != track { samples.removeAll(); track = id }
        samples.removeAll { now-$0.t > Self.window || $0.t > now }
        guard id != nil, let h = boxHeight, h.isFinite, h > 1 else { return nil }
        samples.append((now, log(h)))
        guard samples.count >= Self.minimumSamples, let first = samples.first, now-first.t >= Self.minimumSpan else { return nil }
        let n = Double(samples.count)
        let meanT = samples.reduce(0) { $0+$1.t }/n, meanY = samples.reduce(0) { $0+$1.logH }/n
        var num = 0.0, den = 0.0
        for s in samples { num += (s.t-meanT)*(s.logH-meanY); den += (s.t-meanT)*(s.t-meanT) }
        guard den > 1e-9 else { return nil }
        let slope = num/den // 1/TTC at the middle of the window (the fit averages over it).
        guard slope > 1e-3 else { return .infinity }
        // At a steady closing speed TTC falls 1 s per second, so now it is shorter by the fit's age.
        return max(0.05, 1/slope-(now-meanT))
    }
}

// What a warning says aloud, in Vietnamese, with who and where: "Xe máy phía trước bên phải, giảm tốc".
enum WarningPhrase {
    enum Side { case left, ahead, right }
    // BDD100K classes: person, rider, car, truck, bus, train, motorbike, bicycle.
    static func roadUser(_ classID: Int?) -> String {
        switch classID {
        case 0: return "Người đi bộ"
        case 1, 6: return "Xe máy"
        case 2: return "Ô tô"
        case 3: return "Xe tải"
        case 4: return "Xe buýt"
        case 7: return "Xe đạp"
        default: return "Xe"
        }
    }
    // `x`: the box centre across the picture, 0 (left edge) … 1 (right edge).
    static func side(x: Double?) -> Side { guard let x else { return .ahead }; return x < 0.4 ? .left : x > 0.6 ? .right : .ahead }
    static func text(_ reason: WarningMonitor.Reason, classID: Int? = nil, side: Side = .ahead) -> String {
        let place = side == .left ? " bên trái" : side == .right ? " bên phải" : ""
        switch reason {
        case .collision: return "\(roadUser(classID)) phía trước\(place), giảm tốc"
        case .distance(let limit) where limit <= WarningMonitor.closeAlarm: return "Quá gần \(roadUser(classID).lowercased()) phía trước"
        case .distance(let limit), .speed(let limit, _): return "Giữ khoảng cách, tối thiểu \(Int(limit)) mét"
        }
    }
}

// Chooses between speaking and a short tone each time the alarm is due, so the driver is not flooded:
// a sentence is spoken when the kind of danger is new or more urgent, or after `voiceRepeat` seconds of the
// same one; in between, the repeats are tones.
struct WarningDirector {
    enum Output: Equatable { case speak(String, priority: Int), tone }
    static let voiceRepeat = 8.0
    private var lastKind = 0, lastSpoken = -Double.infinity

    mutating func reset() { lastKind = 0; lastSpoken = -Double.infinity }

    mutating func ring(_ reason: WarningMonitor.Reason, classID: Int?, side: WarningPhrase.Side, voice: Bool, now: Double) -> Output {
        guard voice else { return .tone }
        let kind: Int
        switch reason {
        case .collision: kind = 3
        case .distance(let l) where l <= WarningMonitor.closeAlarm: kind = 2
        case .distance, .speed: kind = 1
        }
        guard kind != lastKind || now-lastSpoken >= Self.voiceRepeat else { return .tone }
        lastKind = kind; lastSpoken = now
        return .speak(WarningPhrase.text(reason, classID: classID, side: side), priority: reason.priority)
    }
}
