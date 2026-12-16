import Shared

/// Turns the iOS probe's report into the shared core's `DeviceCapabilities`, so every later
/// decision (which lenses to offer, which controls are adjustable) is made by the same Kotlin
/// rules on both platforms.
enum SharedBridge {

    @MainActor
    static func capabilities(from report: CapabilityReport) -> DeviceCapabilities {
        let lenses = report.cameras.map { camera in
            LensInfo(
                cameraId: camera.id,
                kind: lensKind(camera.kind),
                isPhysical: !camera.isVirtual,
                focalLength35mm: camera.focalLength35mm.map { KotlinDouble(value: $0) },
                fNumber: KotlinDouble(value: camera.fNumber),
                minFocusDistanceMm: camera.minFocusDistanceMm.map { KotlinDouble(value: Double($0)) },
                supportsManualFocus: camera.manualFocus,
                // iOS reports a 0–1 lens position, never a calibrated distance.
                focusCalibration: .lensPositionOnly,
                supportsRaw: (camera.bayerRaw ?? false) || (camera.appleProRaw ?? false),
                manual: manualControls(for: camera))
        }

        // Manual-control ranges come from the main rear (wide) camera.
        let primary = report.cameras.first { $0.kind == "wide" && $0.position == "back" }
            ?? report.cameras.first

        let manual = primary.map(manualControls(for:))
            ?? ManualControls(iso: nil, shutterSeconds: nil, exposureBiasEv: nil, whiteBalanceKelvin: nil, faceDrivenExposure: false)

        return DeviceCapabilities(
            platform: .ios,
            model: report.model,
            osVersion: report.osVersion,
            androidHardwareLevel: nil,
            lenses: lenses,
            manual: manual)
    }

    /// Capabilities for the one lens the camera is using, from the ranges its photo format
    /// reports once attached. The viewfinder's exposure rules run against this.
    @MainActor
    static func capabilities(for lens: LensOption, ranges: ControlRanges) -> DeviceCapabilities {
        let manual = ManualControls(
            iso: ranges.iso.map { ValueRange(min: $0.lowerBound, max: $0.upperBound) },
            shutterSeconds: ranges.shutterSeconds.map { ValueRange(min: $0.lowerBound, max: $0.upperBound) },
            exposureBiasEv: ValueRange(min: ranges.exposureBias.lowerBound, max: ranges.exposureBias.upperBound),
            whiteBalanceKelvin: ranges.customWhiteBalance ? ValueRange(min: 2000, max: 10000) : nil,
            faceDrivenExposure: true)
        let info = LensInfo(
            cameraId: lens.id,
            kind: lensKind(lens.kind),
            isPhysical: true,
            focalLength35mm: lens.focalLength35mm.map { KotlinDouble(value: $0) },
            fNumber: KotlinDouble(value: lens.fNumber),
            minFocusDistanceMm: lens.minFocusDistanceMm.map { KotlinDouble(value: Double($0)) },
            supportsManualFocus: true,
            focusCalibration: .lensPositionOnly,
            supportsRaw: false,
            manual: manual)
        return DeviceCapabilities(
            platform: .ios, model: "", osVersion: "", androidHardwareLevel: nil,
            lenses: [info], manual: manual)
    }

    /// One lens's manual ranges. Ranges differ per lens, so each lens carries its own.
    private static func manualControls(for camera: CameraReport) -> ManualControls {
        ManualControls(
            iso: camera.customExposure ? span(camera.iso) : nil,
            shutterSeconds: camera.customExposure ? span(camera.shutterSeconds) : nil,
            exposureBiasEv: span(camera.exposureBiasEv),
            // Working Kelvin range Lucent offers when custom white-balance gains are supported.
            // The hardware takes RGB gains; Kelvin is Lucent's conversion (M4).
            whiteBalanceKelvin: camera.whiteBalanceCustomGains ? ValueRange(min: 2000, max: 10000) : nil,
            // isFaceDrivenAutoExposureEnabled exists on iOS 15.4 and later; Lucent requires iOS 18.
            faceDrivenExposure: true)
    }

    private static func span(_ value: ValueSpan) -> ValueRange {
        ValueRange(min: value.min, max: value.max)
    }

    private static func lensKind(_ kind: String) -> LensKind {
        switch kind {
        case "ultraWide": return .ultraWide
        case "wide": return .wide
        case "telephoto": return .telephoto
        case "front": return .front
        case "virtual": return .logical
        default: return .other
        }
    }
}
