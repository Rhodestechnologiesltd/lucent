import AVFoundation
import Foundation

/// Reads what every camera on this iPhone can really do, using only public AVFoundation APIs.
///
/// For each camera it attaches a photo session (configured, never started, so no frames are
/// captured) because RAW and ProRAW support is only reported by a photo output that is connected
/// to that camera. All work runs off the main thread.
enum CapabilityProbe {

    static func run(coreVersion: String) async -> CapabilityReport {
        let granted = await requestCameraAccess()
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let osVersion = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        return await Task.detached(priority: .userInitiated) {
            probe(cameraAccess: granted, osVersion: osVersion, coreVersion: coreVersion)
        }.value
    }

    private static func requestCameraAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }

    private static var deviceTypes: [AVCaptureDevice.DeviceType] {
        [
            .builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera,
            .builtInDualCamera, .builtInDualWideCamera, .builtInTripleCamera,
            .builtInTrueDepthCamera,
        ]
    }

    private static func probe(cameraAccess: Bool, osVersion: String, coreVersion: String) -> CapabilityReport {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: deviceTypes, mediaType: .video, position: .unspecified)
        let cameras = discovery.devices
            .map { probeCamera($0, cameraAccess: cameraAccess) }
            .sorted { sortKey($0) < sortKey($1) }

        return CapabilityReport(
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            model: modelIdentifier(),
            osVersion: osVersion,
            coreVersion: coreVersion,
            cameraAccessGranted: cameraAccess,
            supportsCaptureControls: AVCaptureSession().supportsControls,
            multiCamSupported: AVCaptureMultiCamSession.isMultiCamSupported,
            cameras: cameras)
    }

    private static func probeCamera(_ device: AVCaptureDevice, cameraAccess: Bool) -> CameraReport {
        // Attach a photo session first: it moves the device to its photo format and exposes
        // RAW support. The session is configured but never started.
        let session = AVCaptureSession()
        var photo = PhotoFindings()

        if cameraAccess {
            session.beginConfiguration()
            if session.canSetSessionPreset(.photo) { session.sessionPreset = .photo }
            do {
                let input = try AVCaptureDeviceInput(device: device)
                let output = AVCapturePhotoOutput()
                if session.canAddInput(input) && session.canAddOutput(output) {
                    session.addInput(input)
                    session.addOutput(output)
                    session.commitConfiguration()
                    photo.bayerRaw = !output.availableRawPhotoPixelFormatTypes.isEmpty
                    photo.appleProRaw = output.isAppleProRAWSupported
                    photo.codecs = output.availablePhotoCodecTypes.map { codecName($0) }
                } else {
                    session.commitConfiguration()
                    photo.note = "Could not attach this camera to a photo session."
                }
            } catch {
                session.commitConfiguration()
                photo.note = "Camera input failed: \(error.localizedDescription)"
            }
        } else {
            photo.note = "Camera access not granted, so RAW support was not checked."
        }

        let format = device.activeFormat
        let largest = format.supportedMaxPhotoDimensions.max {
            Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height)
        }

        let report = CameraReport(
            id: device.uniqueID,
            name: device.localizedName,
            kind: kind(of: device),
            deviceType: device.deviceType.rawValue,
            position: positionName(device.position),
            isVirtual: device.isVirtualDevice,
            constituents: device.constituentDevices.map(\.localizedName),
            switchOverZoomFactors: device.virtualDeviceSwitchOverVideoZoomFactors.map(\.doubleValue),
            lensSwitchingLockable: device.isVirtualDevice
                ? device.activePrimaryConstituentDeviceSwitchingBehavior != .unsupported
                : nil,
            focalLength35mm: equivalentFocalLength(
                horizontalFieldOfView: Double(format.videoFieldOfView),
                width: Double(largest?.width ?? 4),
                height: Double(largest?.height ?? 3)),
            fNumber: Double(device.lensAperture),
            minFocusDistanceMm: device.minimumFocusDistance > 0 ? device.minimumFocusDistance : nil,
            autoFocus: device.isFocusModeSupported(.autoFocus) || device.isFocusModeSupported(.continuousAutoFocus),
            manualFocus: device.isFocusModeSupported(.locked) && device.isLockingFocusWithCustomLensPositionSupported,
            customExposure: device.isExposureModeSupported(.custom),
            iso: ValueSpan(min: Double(format.minISO), max: Double(format.maxISO)),
            shutterSeconds: ValueSpan(
                min: format.minExposureDuration.seconds, max: format.maxExposureDuration.seconds),
            exposureBiasEv: ValueSpan(
                min: Double(device.minExposureTargetBias), max: Double(device.maxExposureTargetBias)),
            whiteBalanceCustomGains: device.isLockingWhiteBalanceWithCustomDeviceGainsSupported,
            maxWhiteBalanceGain: Double(device.maxWhiteBalanceGain),
            zoom: ValueSpan(
                min: Double(device.minAvailableVideoZoomFactor), max: Double(device.maxAvailableVideoZoomFactor)),
            maxPhotoWidth: cameraAccess ? largest.map { Int($0.width) } : nil,
            maxPhotoHeight: cameraAccess ? largest.map { Int($0.height) } : nil,
            bayerRaw: photo.bayerRaw,
            appleProRaw: photo.appleProRaw,
            photoCodecs: photo.codecs,
            note: photo.note)

        withExtendedLifetime(session) {}
        return report
    }

    // MARK: - Helpers

    private struct PhotoFindings {
        var bayerRaw: Bool?
        var appleProRaw: Bool?
        var codecs: [String] = []
        var note: String?
    }

    /// 35 mm-equivalent focal length from the field of view, using the diagonal (43.27 mm),
    /// the same convention Apple uses for "24 mm" and similar figures. Approximate.
    static func equivalentFocalLength(horizontalFieldOfView fov: Double, width: Double, height: Double) -> Double? {
        guard fov > 0, fov < 180, width > 0, height > 0 else { return nil }
        let tanHalfHorizontal = tan(fov / 2 * .pi / 180)
        let tanHalfDiagonal = tanHalfHorizontal * (width * width + height * height).squareRoot() / max(width, height)
        return 43.27 / (2 * tanHalfDiagonal)
    }

    private static func kind(of device: AVCaptureDevice) -> String {
        if device.position == .front { return "front" }
        if device.isVirtualDevice { return "virtual" }
        switch device.deviceType {
        case .builtInUltraWideCamera: return "ultraWide"
        case .builtInTelephotoCamera: return "telephoto"
        default: return "wide"
        }
    }

    private static func positionName(_ position: AVCaptureDevice.Position) -> String {
        switch position {
        case .back: return "back"
        case .front: return "front"
        default: return "unspecified"
        }
    }

    private static func codecName(_ codec: AVVideoCodecType) -> String {
        switch codec {
        case .hevc: return "HEIF"
        case .jpeg: return "JPEG"
        default: return codec.rawValue
        }
    }

    /// Back cameras first (ultra wide, wide, telephoto), then virtual, then front.
    private static func sortKey(_ camera: CameraReport) -> Int {
        switch camera.kind {
        case "ultraWide": return 0
        case "wide": return 1
        case "telephoto": return 2
        case "virtual": return 3
        default: return 4
        }
    }

    private static func modelIdentifier() -> String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
