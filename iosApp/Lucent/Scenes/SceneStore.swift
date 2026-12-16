import Foundation
import Observation
import Shared

/// A scene profile in a form Swift can save and edit. Converts to and from the shared
/// Kotlin `SceneProfile`, which is what the rules run on.
struct SceneRecord: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var kind: String
    var builtIn: Bool
    var exposureBiasEv: Double?
    var shutterPrioritySeconds: Double?
    var steadyShutterSeconds: Double?
    var maxIso: Double?
    var whiteBalanceKelvin: Double?
    var faceDrivenExposure: Bool
    var guidance: String

    init(_ profile: SceneProfile) {
        id = profile.profileId
        name = profile.name
        kind = Self.kindName(profile.kind)
        builtIn = profile.builtIn
        exposureBiasEv = profile.exposureBiasEv?.doubleValue
        shutterPrioritySeconds = profile.shutterPrioritySeconds?.doubleValue
        steadyShutterSeconds = profile.steadyShutterSeconds?.doubleValue
        maxIso = profile.maxIso?.doubleValue
        whiteBalanceKelvin = profile.whiteBalanceKelvin?.doubleValue
        faceDrivenExposure = profile.faceDrivenExposure
        guidance = profile.guidance
    }

    var profile: SceneProfile {
        SceneProfile(
            profileId: id,
            name: name,
            kind: Self.kind(named: kind),
            builtIn: builtIn,
            exposureBiasEv: exposureBiasEv.map { KotlinDouble(value: $0) },
            shutterPrioritySeconds: shutterPrioritySeconds.map { KotlinDouble(value: $0) },
            steadyShutterSeconds: steadyShutterSeconds.map { KotlinDouble(value: $0) },
            maxIso: maxIso.map { KotlinDouble(value: $0) },
            whiteBalanceKelvin: whiteBalanceKelvin.map { KotlinDouble(value: $0) },
            faceDrivenExposure: faceDrivenExposure,
            guidance: guidance)
    }

    private static func kindName(_ kind: SceneKind) -> String {
        switch kind {
        case .snowBeach: return "snowBeach"
        case .action: return "action"
        case .night: return "night"
        case .backlitPortrait: return "backlitPortrait"
        default: return "custom"
        }
    }

    private static func kind(named name: String) -> SceneKind {
        switch name {
        case "snowBeach": return .snowBeach
        case "action": return .action
        case "night": return .night
        case "backlitPortrait": return .backlitPortrait
        default: return .custom
        }
    }
}

/// The user's scene profiles: the four built-ins (which can be edited and reset) and any
/// profiles the user made. Saved on the device in UserDefaults.
@MainActor
@Observable
final class SceneStore {

    private struct Stored: Codable {
        var overrides: [SceneRecord] = []
        var customs: [SceneRecord] = []
        var activeID: String?
    }

    private static let key = "lucent.scenes.v1"

    /// Built-ins first (with any edits), then the user's own.
    private(set) var records: [SceneRecord] = []
    private(set) var activeID: String?

    @ObservationIgnored private var stored = Stored()

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode(Stored.self, from: data) {
            stored = decoded
        }
        activeID = stored.activeID
        rebuild()
        if let activeID, record(activeID) == nil { setActive(nil) }
    }

    func record(_ id: String) -> SceneRecord? { records.first { $0.id == id } }

    func profile(_ id: String) -> SceneProfile? { record(id)?.profile }

    func setActive(_ id: String?) {
        activeID = id
        stored.activeID = id
        persist()
    }

    /// True when a built-in has been edited away from its defaults.
    func isEdited(_ id: String) -> Bool { stored.overrides.contains { $0.id == id } }

    func save(_ record: SceneRecord) {
        if record.builtIn {
            stored.overrides.removeAll { $0.id == record.id }
            stored.overrides.append(record)
        } else if let index = stored.customs.firstIndex(where: { $0.id == record.id }) {
            stored.customs[index] = record
        } else {
            stored.customs.append(record)
        }
        persist()
        rebuild()
    }

    func resetBuiltIn(_ id: String) {
        stored.overrides.removeAll { $0.id == id }
        persist()
        rebuild()
    }

    func delete(_ id: String) {
        stored.customs.removeAll { $0.id == id }
        if activeID == id { setActive(nil) }
        persist()
        rebuild()
    }

    /// A new user profile starting from an existing one.
    func duplicate(_ record: SceneRecord) -> SceneRecord {
        let copy = SceneEngine.shared.duplicate(
            profile: record.profile,
            newId: "user.\(UUID().uuidString)",
            newName: "\(record.name) copy")
        return SceneRecord(copy)
    }

    private func rebuild() {
        let builtIns = SceneProfiles.shared.builtIns.map { builtIn -> SceneRecord in
            stored.overrides.first { $0.id == builtIn.profileId } ?? SceneRecord(builtIn)
        }
        records = builtIns + stored.customs
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(stored) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}
