import Foundation

// The collision models the app can run (Settings → "Mô hình va chạm"): one per entry of the bundled manifest
// (FCWModelManifest.swift). Every model is a 16-frame learned model with the same contract (frames [1,16,224,224,3] RGB 0..255
// in, risk out); weights, compute units and thresholds come from the manifest. Foundation only (tested in ios/tests/arbiter).
// Only A+ VN is bundled (5/12/2026); a stored choice that is not listed falls back to the default.
struct CollisionModelKind: RawRepresentable, Hashable {
    let rawValue: String
    init(rawValue: String) { self.rawValue = rawValue }

    var entry: FCWModelEntry? { FCWModelCatalog.entry(rawValue) }
    var vi: String { entry?.label ?? rawValue }
    var subtitle: String { entry?.subtitle ?? "" }
    var isListed: Bool { entry != nil }

    static let defaultsKey = "settings.collisionModel"
    static var defaultKind: CollisionModelKind { CollisionModelKind(rawValue: FCWModelCatalog.defaultID) }
    static var available: [CollisionModelKind] { FCWModelCatalog.entries.map { CollisionModelKind(rawValue: $0.id) } }
    // The corner readout's label ("FCW 0.93 · FastViT SA12").
    var readout: String { vi }
}

// The selected model's own risk levels. The alert engine, the learned gate, the border and the heat map all read the levels from
// `alerts.fcwRiskWarning` / `alerts.fcwRiskDanger`. A manifest model uses its manifest threshold (UNVERIFIED placeholder when
// the manifest says so) unless the driver changed the shared pair in Settings (alerts.fcw_risk_*), which then wins.
extension ThresholdSet {
    func forCollisionModel(_ kind: CollisionModelKind) -> ThresholdSet {
        var s = self
        guard let e = kind.entry else { return s } // not listed: the shared pair
        if let wk = e.warnKey, let dk = e.dangerKey, let w = flat[wk], let dg = flat[dk] { // re-added 16-frame ViT-S models: their own stored pair (as before 3/12)
            s.alerts.fcwRiskWarning = w
            s.alerts.fcwRiskDanger = max(w, dg)
            return s
        }
        let d = ThresholdSet().alerts
        let userEdited = abs(alerts.fcwRiskWarning-d.fcwRiskWarning) > 1e-9 || abs(alerts.fcwRiskDanger-d.fcwRiskDanger) > 1e-9
        if !userEdited {
            s.alerts.fcwRiskWarning = e.threshold
            s.alerts.fcwRiskDanger = max(e.threshold, e.danger)
        }
        return s
    }
}

// One-time move of the saved choice to the only model left (owner order 5/12/2026: A+ VN is the only collision model in the app).
// Any older choice (VN 16 khung, culprit, R3, JEPA, A+ 8 khung, FastViT, X3D, MoViNet, an id nobody knows) becomes A+ VN. Runs once per
// install (flag key); target not listed (package missing): nothing changes, flag stays unset. A stored id that is not listed is anyway
// replaced by the catalog default in CollisionModelChoice.current, so an unknown id never crashes.
enum CollisionModelMigration {
    static let flagKey = "settings.collisionModel.migratedToAplusVN.v1"
    static let target = "video16_version_a_plus_vn"
    @discardableResult
    static func run(_ d: UserDefaults = .standard, targetListed: Bool) -> Bool {
        guard targetListed, !d.bool(forKey: flagKey) else { return false }
        d.set(true, forKey: flagKey)
        d.set(target, forKey: CollisionModelKind.defaultsKey)
        return true
    }
}
