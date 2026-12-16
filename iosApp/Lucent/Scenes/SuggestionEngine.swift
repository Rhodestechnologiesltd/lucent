import Foundation

/// What the camera is seeing right now, from readings Lucent already takes.
/// No location, network or weather: "temperature" here is the colour temperature of the light.
struct SceneSnapshot: Equatable {
    var iso: Double
    var shutterSeconds: Double
    var fNumber: Double
    /// White balance the camera chose, in kelvin (warm light ≈ 2700–3500, daylight ≈ 5500, shade ≈ 7000+).
    var kelvin: Double
    /// Exposure compensation currently set, in EV.
    var exposureBias: Double
    /// Share of the frame clipped to pure white / pure black (from the histogram), when available.
    var highlightsClipped: Double?
    var shadowsClipped: Double?
    /// Share of the frame in the darkest quarter of tones.
    var darkShare: Double?
    /// Local hour, 0–23.
    var hour: Int
    var isVideo: Bool
    var isFrontCamera: Bool
    /// Manual ISO/shutter set by the user: no suggestions then.
    var isManualExposure: Bool
    /// A scene profile or video preset the user already picked.
    var activeSceneID: String?

    /// Scene brightness as EV at ISO 100: about 15 in sun, 12 overcast, 7 indoors, 3 at night.
    /// Exposure compensation is added back, so the value describes the scene, not the setting.
    var sceneEV: Double {
        guard shutterSeconds > 0, iso > 0, fNumber > 0 else { return 10 }
        return log2(fNumber * fNumber / shutterSeconds) - log2(iso / 100) + exposureBias
    }

    var isNightTime: Bool { hour >= 19 || hour < 6 }
    /// A guess from the light alone: warm and dim usually means indoors.
    var looksIndoors: Bool { kelvin < 4200 && sceneEV < 9 }

    /// Builds the dark share and clipping from Lucent's 64-bin histogram (bins are square-root scaled).
    static func shares(fromBins bins: [Float]) -> (dark: Double, total: Double)? {
        let counts = bins.map { Double($0) * Double($0) }
        let total = counts.reduce(0, +)
        guard total > 0, counts.count >= 4 else { return nil }
        let dark = counts.prefix(counts.count / 4).reduce(0, +)
        return (dark / total, total)
    }
}

struct Suggestion: Equatable, Identifiable {
    enum Action: Equatable {
        case sceneProfile(String)
        case videoPreset(String)
        case exposureBias(Double)
    }

    let id: String
    let title: String
    /// Why, in one short sentence, from the measured light.
    let reason: String
    let action: Action
}

/// Suggests one change at a time, only from what is measured. Never applies anything itself.
enum SuggestionEngine {

    static func suggest(_ s: SceneSnapshot) -> Suggestion? {
        // Someone exposing by hand knows what they want.
        if s.isManualExposure { return nil }
        let ev = s.sceneEV
        let sceneChosen = s.activeSceneID != nil
        let place = s.looksIndoors ? "indoors" : (s.isNightTime ? "outside at night" : "outside")

        // 1. Dim light. After dark the threshold is a little higher (street light at night).
        let dimLimit = s.isNightTime ? 5.5 : 4.5
        if !sceneChosen && ev < dimLimit {
            let reason = "Dim light \(place) (about EV \(Int(ev.rounded()))). Slower shutter, less noise; hold steady."
            return s.isVideo
                ? Suggestion(id: "night", title: "Night / Dark", reason: reason,
                             action: .videoPreset("video.lowlight"))
                : Suggestion(id: "night", title: "Evening / Night", reason: reason,
                             action: .sceneProfile("builtin.night"))
        }

        // 2. Bright background with a dark subject.
        if !sceneChosen, ev >= 9, let high = s.highlightsClipped, let dark = s.darkShare,
           high > 0.03, dark > 0.35 {
            let reason = "Bright background, dark subject. Exposes for the face instead of the sky."
            return s.isVideo
                ? Suggestion(id: "backlit", title: "Backlit", reason: reason, action: .videoPreset("video.backlit"))
                : Suggestion(id: "backlit", title: "Backlit Portrait", reason: reason,
                             action: .sceneProfile("builtin.backlit-portrait"))
        }

        // 3. Very bright daylight: snow, sand, water or white walls in sun turn grey without help.
        if !sceneChosen && !s.isFrontCamera && ev >= 15.5 && s.kelvin >= 5000
            && (s.highlightsClipped ?? 0) < 0.02 {
            let reason = "Very bright light (about EV \(Int(ev.rounded()))). Keeps snow, sand and water white, not grey."
            return s.isVideo
                ? Suggestion(id: "bright", title: "Snow / Beach", reason: reason, action: .videoPreset("video.snowbeach"))
                : Suggestion(id: "bright", title: "Snow / Beach", reason: reason,
                             action: .sceneProfile("builtin.snow-beach"))
        }

        // 4. Clipped highlights: a small step down, never below −2 EV.
        if let high = s.highlightsClipped, high > 0.04, s.exposureBias > -2 {
            let step = s.exposureBias - 0.7 < -2 ? -2 - s.exposureBias : -0.7
            return Suggestion(id: "highlights", title: "\(format(step)) EV",
                              reason: "Bright areas are losing detail (\(Int((high * 100).rounded()))% pure white).",
                              action: .exposureBias(step))
        }

        // 5. Crushed shadows in reasonable light, with no highlights at risk.
        if ev >= dimLimit, let low = s.shadowsClipped, low > 0.10, (s.highlightsClipped ?? 0) < 0.005,
           s.exposureBias < 2 {
            let step = s.exposureBias + 0.7 > 2 ? 2 - s.exposureBias : 0.7
            return Suggestion(id: "shadows", title: "\(format(step)) EV",
                              reason: "Dark areas are losing detail (\(Int((low * 100).rounded()))% pure black).",
                              action: .exposureBias(step))
        }
        return nil
    }

    static func format(_ ev: Double) -> String {
        let rounded = (ev * 10).rounded() / 10
        return rounded > 0 ? "+\(rounded)" : "\(rounded)".replacingOccurrences(of: "-", with: "−")
    }
}

/// Keeps suggestions calm: a suggestion appears only after the scene has held for a moment,
/// goes away when the scene changes, and stays away for two minutes once dismissed.
struct SuggestionTracker {
    static let settle: TimeInterval = 1.2
    static let linger: TimeInterval = 1.5
    static let quiet: TimeInterval = 120

    private(set) var shown: Suggestion?
    private var candidate: Suggestion?
    private var candidateSince: Date?
    private var missingSince: Date?
    private var dismissed: [String: Date] = [:]

    mutating func update(_ latest: Suggestion?, now: Date) -> Suggestion? {
        let latest = latest.flatMap { suggestion -> Suggestion? in
            if let at = dismissed[suggestion.id], now.timeIntervalSince(at) < Self.quiet { return nil }
            return suggestion
        }
        if let latest {
            missingSince = nil
            if candidate?.id != latest.id {
                candidate = latest
                candidateSince = now
            }
            if let since = candidateSince, now.timeIntervalSince(since) >= Self.settle {
                shown = latest
            }
        } else {
            candidate = nil
            candidateSince = nil
            if shown != nil {
                if let since = missingSince {
                    if now.timeIntervalSince(since) >= Self.linger { shown = nil }
                } else {
                    missingSince = now
                }
            }
        }
        return shown
    }

    /// Hides the suggestion (after Apply or ×) and keeps it quiet for a while.
    mutating func dismiss(_ id: String, now: Date) {
        dismissed[id] = now
        if shown?.id == id { shown = nil }
        if candidate?.id == id { candidate = nil; candidateSince = nil }
    }
}
