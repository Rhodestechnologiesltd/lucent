import Foundation

/// Everything the M1 probe learned about this iPhone's cameras.
/// Plain value types, so it can be built off the main thread and saved as JSON.
struct CapabilityReport: Codable, Sendable {
    var generatedAt: String
    /// Hardware identifier, e.g. "iPhone17,1". Apple's model list maps it to a marketing name.
    var model: String
    var osVersion: String
    var coreVersion: String
    var cameraAccessGranted: Bool
    /// iOS 18 capture controls (the Camera Control button on iPhone 16 and later).
    var supportsCaptureControls: Bool
    var multiCamSupported: Bool
    var cameras: [CameraReport]

    /// Writes the report to a temporary JSON file for sharing (AirDrop, Files, Mail).
    func writeJSON() throws -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lucent-capabilities-\(model).json")
        try encoder.encode(self).write(to: url, options: .atomic)
        return url
    }
}

struct ValueSpan: Codable, Sendable {
    var min: Double
    var max: Double
}

struct CameraReport: Codable, Sendable, Identifiable {
    /// AVCaptureDevice.uniqueID
    var id: String
    var name: String
    /// "ultraWide", "wide", "telephoto", "front" or "virtual"
    var kind: String
    var deviceType: String
    var position: String

    // Lens switching
    var isVirtual: Bool
    var constituents: [String]
    var switchOverZoomFactors: [Double]
    /// Virtual devices only: whether the active lens can be pinned. Nil for physical lenses,
    /// which never switch.
    var lensSwitchingLockable: Bool?

    // Optics
    var focalLength35mm: Double?
    var fNumber: Double
    var minFocusDistanceMm: Int?
    var autoFocus: Bool
    var manualFocus: Bool

    // Exposure and colour (for the photo format)
    var customExposure: Bool
    var iso: ValueSpan
    var shutterSeconds: ValueSpan
    var exposureBiasEv: ValueSpan
    var whiteBalanceCustomGains: Bool
    var maxWhiteBalanceGain: Double
    var zoom: ValueSpan

    // Photo output (needs camera access; nil when not checked)
    var maxPhotoWidth: Int?
    var maxPhotoHeight: Int?
    var bayerRaw: Bool?
    var appleProRaw: Bool?
    var photoCodecs: [String]
    var note: String?
}
