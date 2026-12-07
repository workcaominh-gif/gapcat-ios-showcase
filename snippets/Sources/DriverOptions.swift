import Foundation

// The driver's switches (Settings → warning options), applied on top of the engineer's thresholds.
// Foundation only (tested in ios/tests/arbiter). The engineer's numbers stay the reference; these only switch a
// warning off, choose the FCW source, or scale the anti-fatigue rules by a simple preset.

// The FCW source. Since 2/12/2026 (the owner: no TTC rules in the collision warning) the learned model is the only one;
// the old stored values "auto" (model + TTC rule) and "rule" (TTC rule only) decode as .learned.
enum FcwMode: String, CaseIterable {
    case learned   // the learned model only; when it is not available there is no collision warning (no rule fallback)
    init?(rawValue: String) { guard ["learned", "auto", "rule"].contains(rawValue) else { return nil }; self = .learned }
    var vi: String { "Chỉ mô hình học" }
}

enum CalloutLoad: String, CaseIterable {
    case few, normal, many
    var vi: String { switch self { case .few: "Ít cảnh báo"; case .normal: "Vừa"; case .many: "Nhiều cảnh báo" } }
}

struct DriverOptions: Equatable {
    var fcw = true            // "Cảnh báo va chạm (FCW)"
    var fcwMode = FcwMode.learned
    var ldw = true            // "Cảnh báo lệch làn (LDW)"
    var signs = true          // "Biển báo tốc độ": detection and reading
    var overspeed = true      // "Cảnh báo vượt tốc độ"
    var load = CalloutLoad.normal // "Chống quá tải cảnh báo"
    var driverResponse = true // "Mô hình học chỉ cảnh báo khi đang tăng tốc" (the acceleration gate)

    // The engine configuration: the engineer's, with the driver's switches and the anti-fatigue preset.
    //   few:    cool-downs x2, at most half as many callouts a minute (at least 2)
    //   normal: the engineer's numbers unchanged
    //   many:   cool-downs x0.5, twice as many callouts a minute (at most 20)
    // Danger callouts keep their own rules (cap exemption, escalation bypass) in every preset.
    func applied(to base: AlertConfig) -> AlertConfig {
        var c = base
        func off(_ k: String, _ on: Bool) { if !on { c.enabled[k] = false } }
        off("collision", fcw)
        off("lane_departure", ldw)
        off("over_limit", overspeed && signs)
        off("sign_info", signs)
        switch load {
        case .normal: break
        case .few:
            for k in AlertConfig.kindNames { c.cooldown[k] = (c.cooldown[k] ?? 0)*2 }
            c.maxCalloutsPerMinute = max(2, c.maxCalloutsPerMinute/2)
        case .many:
            for k in AlertConfig.kindNames { c.cooldown[k] = (c.cooldown[k] ?? 0)*0.5 }
            c.maxCalloutsPerMinute = min(20, c.maxCalloutsPerMinute*2)
        }
        return c
    }
}
