import Foundation
import Accelerate
import CoreML

// The small FCW models the app can run, built at runtime from the bundled manifest (fcw_models_manifest.json, written by
// ios/tools/fcw_bundle_models.py; schema in docs/FCW_SMALL_MODELS_STATE.md). Foundation only (tested in ios/tests/arbiter).
// A model whose package is not in the bundle is not listed; a bad or missing manifest gives an empty list. Nothing here crashes.
struct FCWModelEntry: Equatable {
    enum Units: String { case cpuOnly, cpuAndGPU, all, cpuAndNeuralEngine }
    let id: String
    let label: String          // Vietnamese, 1-3 words
    let subtitle: String       // Vietnamese, at most 6 words
    let bundledName: String    // compiled model in the app (<name>.mlmodelc)
    let units: Units           // the only compute units this model may use (the Neural Engine gives wrong fp16 values for several)
    let threshold: Double      // warning level on the risk
    let thresholdVerified: Bool
    let danger: Double         // danger level on the risk (>= threshold)
    let heavy: Bool
    let frames: Int            // input window length (frames of the model input [1, frames, side, side, 3])
    let side: Int              // input side in pixels
    let golden: String?        // optional self-check file in LearnedSelfCheck; nil = no load-time self-check
    var warnKey: String? = nil   // optional stored per-model pair in the ThresholdSet (e.g. learned.student_vn_warn): the driver's saved values win over `threshold`/`danger`
    var dangerKey: String? = nil
    var packageName: String { bundledName + ".mlpackage" }

    static let placeholderThreshold = 0.90   // UNVERIFIED placeholder: high on purpose, so an unverified model alerts less, not more
    static let placeholderDanger = 0.95
}

enum FCWModelManifest {
    static let defaultID = "video16_version_a_plus_vn" // "A+ VN", the only model in the app (owner order 5/12/2026)
    static let resourceName = "fcw_models_manifest"

    struct Parsed: Equatable { var entries: [FCWModelEntry]; var defaultID: String?; var issues: [String] }

    // `isInstalled(bundledName)`: whether the compiled package is in the app. Entries that fail it are dropped (with an issue note).
    static func parse(_ data: Data?, isInstalled: (String) -> Bool) -> Parsed {
        var out = Parsed(entries: [], defaultID: nil, issues: [])
        guard let data, let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let models = root["models"] as? [[String: Any]] else {
            out.issues.append("manifest missing or unreadable"); return out
        }
        out.defaultID = root["default"] as? String
        var seen = Set<String>()
        for m in models {
            guard let id = (m["id"] as? String)?.trimmingCharacters(in: .whitespaces), !id.isEmpty, seen.insert(id).inserted else { out.issues.append("model without a unique id skipped"); continue }
            guard let file = m["file"] as? String, !file.isEmpty else { out.issues.append("\(id): no file, skipped"); continue }
            let stem = (file as NSString).deletingPathExtension
            guard !stem.isEmpty, isInstalled(stem) else { out.issues.append("\(id): package \(file) not in the app, not listed"); continue }
            var units = Entry.Units.cpuOnly
            if let u = m["compute_units"] as? String {
                if let parsed = Entry.Units(rawValue: u) { units = parsed } else { out.issues.append("\(id): unknown compute_units \(u), using cpuOnly") }
            } else { out.issues.append("\(id): no compute_units, using cpuOnly") }
            var threshold = Entry.placeholderThreshold
            var verified = (m["threshold_verified"] as? Bool) == true
            if let t = (m["threshold"] as? NSNumber)?.doubleValue, t.isFinite, t > 0, t < 1 { threshold = t }
            else { verified = false; out.issues.append("\(id): no valid threshold, placeholder \(Entry.placeholderThreshold) (UNVERIFIED)") }
            var danger = max(threshold, Entry.placeholderDanger)
            if let d = (m["danger"] as? NSNumber)?.doubleValue, d.isFinite, d >= threshold, d <= 1 { danger = d }
            let label = (m["label"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? id
            var frames = 16, side = 224 // the 16 x 224 contract unless the manifest says otherwise
            if let f = (m["frames"] as? NSNumber)?.intValue, let sd = (m["side"] as? NSNumber)?.intValue {
                if FCWModelIO.parseInput([1, f, sd, sd, 3]) != nil { frames = f; side = sd } else { out.issues.append("\(id): bad frames/side \(f)x\(sd), using 16x224") }
            }
            out.entries.append(Entry(id: id, label: label, subtitle: (m["subtitle"] as? String) ?? "", bundledName: stem, units: units,
                                     threshold: threshold, thresholdVerified: verified, danger: danger, heavy: (m["heavy"] as? Bool) == true, frames: frames, side: side,
                                     golden: (m["golden"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                                     warnKey: ((m["threshold_keys"] as? [String: Any])?["warn"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                                     dangerKey: ((m["threshold_keys"] as? [String: Any])?["danger"] as? String).flatMap { $0.isEmpty ? nil : $0 }))
        }
        return out
    }
    typealias Entry = FCWModelEntry

    // The default: the manifest's own default if listed, else FastViT-SA12 if listed, else the first listed one.
    static func defaultEntry(_ entries: [FCWModelEntry], manifestDefault: String? = nil) -> FCWModelEntry? {
        if let d = manifestDefault, let e = entries.first(where: { $0.id == d }) { return e }
        return entries.first(where: { $0.id == defaultID }) ?? entries.first
    }
}

// The model's input and outputs as Core ML reports them (LearnedCollisionModel reads them at load; pure here so they are tested).
enum FCWInputKind: Equatable { case float32, float16 }

enum FCWModelIO {
    // The input dtype the package declares (build 895 bug: the 16-frame packages declare Float16 and were all rejected as "not float32").
    static func inputKind(_ t: MLMultiArrayDataType) -> FCWInputKind? {
        switch t { case .float32: return .float32; case .float16: return .float16; default: return nil }
    }
    // `count` packed RGB bytes (0..255) into the model input in its declared dtype. float32: vImage straight into dst (the
    // original path, byte-identical). float16: the same conversion into `scratch` (count floats), then to half precision
    // (0..255 integers are exact in float16).
    static func fillRGB(_ src: UnsafeMutablePointer<UInt8>, count: Int, into dst: UnsafeMutableRawPointer, kind: FCWInputKind, scratch: UnsafeMutablePointer<Float>?) {
        var s = vImage_Buffer(data: src, height: 1, width: vImagePixelCount(count), rowBytes: count)
        switch kind {
        case .float32:
            var o = vImage_Buffer(data: dst, height: 1, width: vImagePixelCount(count), rowBytes: count*4)
            vImageConvert_Planar8toPlanarF(&s, &o, 255, 0, vImage_Flags(kvImageNoFlags))
        case .float16:
            guard let scratch else { return }
            var f = vImage_Buffer(data: scratch, height: 1, width: vImagePixelCount(count), rowBytes: count*4)
            vImageConvert_Planar8toPlanarF(&s, &f, 255, 0, vImage_Flags(kvImageNoFlags))
            var o = vImage_Buffer(data: dst, height: 1, width: vImagePixelCount(count), rowBytes: count*2)
            vImageConvert_PlanarFtoPlanar16F(&f, &o, vImage_Flags(kvImageNoFlags))
        }
    }
    // [1, frames, side, side, 3] (channels last, one clip, square frames). 8 x 160, 8 x 224 and 16 x 224 are the shipped ones.
    static func parseInput(_ shape: [Int]) -> (frames: Int, side: Int)? {
        guard shape.count == 5, shape[0] == 1, shape[4] == 3, shape[2] == shape[3], (1...32).contains(shape[1]), (64...512).contains(shape[2]) else { return nil }
        return (shape[1], shape[2])
    }
    // The heat output is the 14 x 14 grid; any other (or no) `heat` output means "no heat map" for this model.
    static func hasHeat(outputShapes: [String: [Int]], srcSide: Int) -> Bool {
        guard let h = outputShapes["heat"] else { return false }
        return h.reduce(1, *) == srcSide*srcSide
    }
    // Heat-map settings are shown unless the selected package is known to lack the heat output.
    static func showHeatSettings(heatmapPackage: Bool?) -> Bool { heatmapPackage != false }
    // -fcwUnits cpu|gpu|all|ane (launch argument, applies to the selected FCW model), else the manifest's units.
    static func units(override: String?, manifest: FCWModelEntry.Units) -> FCWModelEntry.Units {
        switch override {
        case "cpu": return .cpuOnly
        case "gpu": return .cpuAndGPU
        case "all": return .all
        case "ane": return .cpuAndNeuralEngine
        default: return manifest
        }
    }
}

// The runtime list. Loaded once from the app bundle; tests install their own.
enum FCWModelCatalog {
    private static let lock = NSLock()
    private static var _parsed: FCWModelManifest.Parsed?

    static var parsed: FCWModelManifest.Parsed {
        lock.lock(); defer { lock.unlock() }
        if let p = _parsed { return p }
        let url = Bundle.main.url(forResource: FCWModelManifest.resourceName, withExtension: "json")
        let p = FCWModelManifest.parse(url.flatMap { try? Data(contentsOf: $0) }) { Bundle.main.url(forResource: $0, withExtension: "mlmodelc") != nil }
        _parsed = p
        return p
    }
    static func install(_ p: FCWModelManifest.Parsed?) { lock.lock(); _parsed = p; lock.unlock() } // tests

    static var entries: [FCWModelEntry] { parsed.entries }
    static func entry(_ id: String) -> FCWModelEntry? { entries.first { $0.id == id } }
    static var defaultID: String { FCWModelManifest.defaultEntry(entries, manifestDefault: parsed.defaultID)?.id ?? FCWModelManifest.defaultID }
}
