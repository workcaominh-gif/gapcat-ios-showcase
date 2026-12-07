import Foundation

// Per-frame perception events in, at most one callout per frame out. Port of edge/alerts/prioritiser.py:
// events -> thresholds -> alerts -> gates -> persistence -> priority -> anti-fatigue -> fold -> callout.
// Stateful (one per drive) and deterministic. Foundation only.

enum SuppressReason: String, CaseIterable {
    case disabled, lowConfidence = "low_confidence", standstill, ldwMinSpeed = "ldw_min_speed", ldwIndicator = "ldw_indicator_on"
    case fcwMinSpeed = "fcw_min_speed", persisting, cooldown, notEscalated = "not_escalated", alreadyAnnounced = "already_announced"
    case rateCap = "rate_cap", outranked, noRoom = "no_room"
}

struct Suppressed: Equatable { let kind: AlertKind; let severity: AlertSeverity?; let reason: SuppressReason }

struct StepResult {
    let t: Double
    var callout: Callout?
    var suppressed: [Suppressed] = []
    var alerts: [Alert] = []
    var speedKmh: Double?
}

struct AlertPrioritiser {
    static let eps = 1e-9, window = 60.0
    private(set) var config: AlertConfig
    private struct Track { var first: Double; var last: Double; var since: [Int: Double] = [:]; var spokenSev: Int?; var spokenT = -Double.infinity }
    private struct Key: Hashable { let kind: AlertKind; let subject: String }
    private var tracks: [Key: Track] = [:]
    private var lastSpoken: [AlertKind: Double] = [:]
    private var spokenTimes: [Double] = []
    private var lastLimit: String?
    private var lastT = -Double.infinity

    init(config: AlertConfig = AlertConfig()) { self.config = config }

    mutating func reset() { tracks = [:]; lastSpoken = [:]; spokenTimes = []; lastLimit = nil; lastT = -.infinity }
    // Forget what has persisted so far (the pipeline was degraded): evidence must be rebuilt.
    mutating func resetTracks() { tracks = [:] }

    private static func finite(_ x: Double?) -> Double? { x.flatMap { $0.isFinite ? $0 : nil } }

    func buildAlerts(_ events: [AlertEvent], speed: Double?) -> ([Alert], [Suppressed]) {
        let c = config
        var gated: [Suppressed] = []
        var best: [AlertKind: Alert] = [:]
        func offer(_ a: Alert) { if let cur = best[a.kind], a.severity <= cur.severity { return }; best[a.kind] = a }
        func gate(_ k: AlertKind, _ s: AlertSeverity?, _ r: SuppressReason) { gated.append(Suppressed(kind: k, severity: s, reason: r)) }
        let standstill = speed.map { $0 < c.standstillKmh } ?? false
        for ev in events {
            switch ev {
            case .fcw(let e):
                guard let sev = fcwSeverity(e) else { continue }
                let k = AlertKind.collision
                if !c.isEnabled(k) { gate(k, sev, .disabled) }
                else if e.confidence < c.minEventConfidence { gate(k, sev, .lowConfidence) }
                else if standstill && sev < .danger { gate(k, sev, .standstill) } // build 910 behaviour (owner 5/12/2026)
                else if sev < .danger, let v = speed, v < c.fcwMinSpeedKmh { gate(k, sev, .fcwMinSpeed) }
                else {
                    let cls = AlertVocabulary.objectClasses.contains(e.objectClass) ? e.objectClass : "car"
                    let b = AlertVocabulary.bearings.contains(e.bearing) ? e.bearing : "ahead"
                    offer(Alert(kind: k, severity: sev, t: e.t, objectClass: cls, bearing: b))
                }
            case .ldw(let e):
                let k = AlertKind.laneDeparture
                guard AlertVocabulary.sides.contains(e.side), let offset = Self.finite(e.offset) else { continue }
                let threshold = c.ldwOffsetWarning + (e.indicatorUnknown ? c.ldwUnknownIndicatorExtra : 0)
                if abs(offset) < threshold { continue }
                let sev = AlertSeverity.warning
                if !c.isEnabled(k) { gate(k, sev, .disabled) }
                else if e.confidence < c.minEventConfidence { gate(k, sev, .lowConfidence) }
                else if e.indicatorOn { gate(k, sev, .ldwIndicator) }
                else if standstill { gate(k, sev, .standstill) }
                else if speed.map({ $0 < c.ldwMinSpeedKmh }) ?? true { gate(k, sev, .ldwMinSpeed) }
                else { offer(Alert(kind: k, severity: sev, t: e.t, subject: e.side, side: e.side)) }
            case .sign(let e):
                let limit = e.limitKmh
                guard 0 < limit && limit <= 999 else { continue }
                let v = Self.finite(e.speedKmh) ?? speed
                let over = v.map { $0-Double(limit) }
                let k: AlertKind, sev: AlertSeverity
                if let over, over > c.overspeedMarginKmh { k = .overLimit; sev = over >= c.overspeedDangerKmh ? .danger : .warning }
                else { k = .signInfo; sev = .advisory }
                if !c.isEnabled(k) { gate(k, sev, .disabled) }
                else if e.confidence < c.minEventConfidence { gate(k, sev, .lowConfidence) }
                else if standstill { gate(k, sev, .standstill) }
                else { offer(Alert(kind: k, severity: sev, t: e.t, subject: String(limit), limitKmh: limit, speedKmh: k == .overLimit ? v! : 0)) }
            }
        }
        return (best.values.sorted { $0.kind.rank < $1.kind.rank }, gated)
    }

    func fcwSeverity(_ e: FcwEvent) -> AlertSeverity? {
        let c = config
        var sev: AlertSeverity?
        if let ttc = Self.finite(e.ttc), ttc > 0 {
            if ttc <= c.fcwTTCDanger { sev = .danger } else if ttc < c.fcwTTCWarning { sev = .warning }
        }
        if let risk = Self.finite(e.risk) {
            let r: AlertSeverity? = risk >= c.fcwRiskDanger ? .danger : risk >= c.fcwRiskWarning ? .warning : nil
            if let r, sev == nil || r > sev! { sev = r }
        }
        return sev
    }

    // One frame. Time must not go backwards (returns nil if it does; Python raises).
    mutating func step(t: Double, events: [AlertEvent], speedKmh: Double? = nil) -> StepResult? {
        guard t >= lastT-Self.eps else { return nil }
        lastT = t
        var speed = Self.finite(speedKmh)
        if speed == nil { speed = events.lazy.compactMap { Self.finite($0.speedKmh) }.first }
        let built = buildAlerts(events, speed: speed)
        let alerts = built.0
        var suppressed = built.1
        var result = StepResult(t: t, callout: nil, suppressed: [], alerts: alerts, speedKmh: speed)
        updateTracks(t, alerts)
        var ready: [Alert] = []
        for a in alerts {
            let tr = tracks[Key(kind: a.kind, subject: a.subject)]!
            if t-(tr.since[a.severity.rawValue] ?? t) >= config.persistS(a.kind)-Self.eps { ready.append(a) }
            else { suppressed.append(Suppressed(kind: a.kind, severity: a.severity, reason: .persisting)) }
        }
        ready.sort { ($0.kind.rank, -$0.severity.rawValue) < ($1.kind.rank, -$1.severity.rawValue) }
        for (i, a) in ready.enumerated() {
            if let reason = verdict(a, t: t, checkCap: true) {
                suppressed.append(Suppressed(kind: a.kind, severity: a.severity, reason: reason))
                if reason == .cooldown { // The floor stays with this alert until its cool-down is over.
                    suppressed += ready[(i+1)...].map { Suppressed(kind: $0.kind, severity: $0.severity, reason: .outranked) }
                    break
                }
                continue
            }
            result.suppressed = suppressed
            speak(&result, t: t, primary: a, rest: Array(ready[(i+1)...]))
            return result
        }
        result.suppressed = suppressed
        return result
    }

    private mutating func updateTracks(_ t: Double, _ alerts: [Alert]) {
        let tol = config.dropoutTolerance
        for a in alerts {
            let key = Key(kind: a.kind, subject: a.subject)
            var tr = tracks[key]
            if tr == nil || t-tr!.last > tol+Self.eps { tr = Track(first: t, last: t) }
            tr!.last = t
            for level in 1...3 {
                if a.severity.rawValue >= level { if tr!.since[level] == nil { tr!.since[level] = t } } else { tr!.since[level] = nil }
            }
            tracks[key] = tr
        }
        for (key, tr) in tracks where t-tr.last > tol+Self.eps { tracks[key] = nil }
    }

    private func verdict(_ a: Alert, t: Double, checkCap: Bool) -> SuppressReason? {
        let c = config
        guard let tr = tracks[Key(kind: a.kind, subject: a.subject)] else { return nil }
        if a.kind == .signInfo && lastLimit == a.subject { return .alreadyAnnounced }
        let last = lastSpoken[a.kind]
        let cooling = last.map { t-$0 < c.cooldownS(a.kind)-Self.eps } ?? false
        let escalated = tr.spokenSev.map { a.severity.rawValue > $0 } ?? false
        if tr.spokenSev != nil && !escalated {
            if c.repeatSameSeverityAfter.map({ t-tr.spokenT < $0-Self.eps }) ?? true { return cooling ? .cooldown : .notEscalated }
        }
        if cooling && !(escalated && c.cooldownBypassOnEscalation) { return .cooldown }
        if checkCap && !(a.severity == .danger && c.capExemptDanger) {
            let recent = spokenTimes.filter { $0 > t-Self.window+Self.eps }.count
            if recent >= c.maxCalloutsPerMinute { return .rateCap }
        }
        return nil
    }

    private mutating func speak(_ result: inout StepResult, t: Double, primary: Alert, rest: [Alert]) {
        let foldable = rest.filter { verdict($0, t: t, checkCap: false) == nil }
        let callout = AlertTemplates.compose(primary, foldable, maxWords: config.mergeMaxWords)
        result.callout = callout
        let covered = Set([primary.kind]+callout.folded)
        for a in [primary]+rest {
            if covered.contains(a.kind) {
                let key = Key(kind: a.kind, subject: a.subject)
                tracks[key]!.spokenSev = max(tracks[key]!.spokenSev ?? 0, a.severity.rawValue)
                tracks[key]!.spokenT = t
                lastSpoken[a.kind] = t
                if a.kind == .overLimit || a.kind == .signInfo { lastLimit = a.subject }
            } else if foldable.contains(where: { $0.kind == a.kind }) {
                result.suppressed.append(Suppressed(kind: a.kind, severity: a.severity, reason: .noRoom))
            } else {
                result.suppressed.append(Suppressed(kind: a.kind, severity: a.severity, reason: verdict(a, t: t, checkCap: false) ?? .outranked))
            }
        }
        spokenTimes = spokenTimes.filter { $0 > t-Self.window }+[t]
    }
}
