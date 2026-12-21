@preconcurrency import AVFoundation
import Shared
import Foundation

/// A lens the user can pick: the back physical lenses and the front camera.
/// Always a physical camera, so it never switches by itself.
struct LensOption: Identifiable, Equatable, Sendable {
    let id: String          // AVCaptureDevice.uniqueID
    let kind: String        // "ultraWide", "wide", "telephoto", "front"
    let label: String       // "0.5×", "1×", "4×"
    let name: String        // "Ultra Wide", "Main", "Telephoto"
    let focalLength35mm: Double?
    let fNumber: Double
    let minFocusDistanceMm: Int?
    /// 1 = the lens as it is. 2 = the centre of a 48 MP sensor read out at 12 MP: the "8×" on a
    /// 4× telephoto, full sensor resolution with no digital upscaling (as Apple's Camera does).
    var zoom: Double = 1

    /// The physical camera. A crop option shares it with its lens ("<uniqueID>#2").
    var deviceID: String { String(id.split(separator: "#").first ?? Substring(id)) }

    static func zoom(fromID id: String) -> Double {
        id.split(separator: "#").dropFirst().first.flatMap { Double($0) } ?? 1
    }
}

/// What the active lens allows, read from its photo format once the lens is attached.
/// Ranges differ per lens (on iPhone 17 Pro the main lens starts at ISO 54, the others at 15).
struct ControlRanges: Sendable, Equatable {
    var iso: ClosedRange<Double>?
    var shutterSeconds: ClosedRange<Double>?
    var exposureBias: ClosedRange<Double>
    var customWhiteBalance: Bool
}

/// The file format of captured photos.
enum CaptureFormat: String, Sendable, CaseIterable {
    /// HEIF only (iOS's processed photo).
    case heif
    /// Bayer RAW (DNG) plus HEIF. Unprocessed sensor data, captured at 12 MP.
    case raw
    /// Apple ProRAW (DNG) plus HEIF. Apple's multi-frame processing in a RAW container, 48 MP.
    case proRaw

    var label: String {
        switch self {
        case .heif: return "HEIF"
        case .raw: return "RAW"
        case .proRaw: return "ProRAW"
        }
    }
}

/// What a newly attached lens offers.
struct LensSetup: Sendable, Equatable {
    var ranges: ControlRanges
    var formats: [CaptureFormat]
    var format: CaptureFormat
    /// Present in video mode: the recording settings in effect and what else the lens offers.
    var video: VideoSetup? = nil
}

/// The files one capture produced. With RAW formats both are present.
struct CapturedPhoto: Sendable {
    var processed: Data?
    var raw: Data?
}

/// What the camera is actually doing right now, read ten times a second.
struct ExposureReading: Sendable, Equatable {
    var iso: Double
    var shutterSeconds: Double
    /// How far the current exposure is from what the meter wants, in EV. 0 = metered exposure.
    var meterOffset: Double
    var kelvin: Double
}

/// How hard the camera is working, from iOS's system pressure (heat and power).
enum ThermalLevel: Int, Sendable, Comparable {
    case nominal, fair, serious, critical, shutdown

    init(_ level: AVCaptureDevice.SystemPressureState.Level) {
        switch level {
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        case .shutdown: self = .shutdown
        default: self = .nominal
        }
    }

    static func < (a: ThermalLevel, b: ThermalLevel) -> Bool { a.rawValue < b.rawValue }
}

/// Things that happen to the camera outside the user's control.
enum CameraEvent: Sendable {
    case interrupted(String)
    case interruptionEnded
    case runtimeError(String)
    case pressure(String?)   // nil when back to normal
    /// The lens position (0 = closest, 1 = farthest) and whether autofocus is still moving.
    case focus(lensPosition: Float, adjusting: Bool)
    /// Focus went back to continuous autofocus (new lens, or the scene changed after a tap).
    case focusReturnedToAuto
    case exposure(ExposureReading)
    /// iOS is about to stop the camera because the phone is too hot.
    case thermalShutdown
    /// The camera's heat and power state, for easing off the live-frame tools.
    case thermal(ThermalLevel)
    /// Microphone level in dBFS in video mode; nil when recording without sound.
    case audioLevel(Double?)
    /// The movie file has started (the first frames are being written).
    case recordingStarted
    /// Recording ended. The file URL when there is something to save, otherwise a reason.
    case recordingFinished(URL?, String?)
}

enum CameraError: LocalizedError {
    case noCamera
    case cannotAddInput
    case cannotAddOutput
    case noPhotoData
    case photosAccessDenied
    case captureTimedOut
    case cannotRecord

    var errorDescription: String? {
        switch self {
        case .noCamera: return "No back camera was found."
        case .cannotAddInput: return "The camera could not be connected."
        case .cannotAddOutput: return "Photo capture could not be set up."
        case .noPhotoData: return "The photo came back empty."
        case .photosAccessDenied: return "Lensora may not add photos to your library. Allow it in Settings > Privacy & Security > Photos."
        case .captureTimedOut: return "The camera did not deliver the photo. Try again, or switch the format back to HEIF."
        case .cannotRecord: return "Video recording could not be set up on this lens."
        }
    }
}

/// Owns the capture session. Every session change runs on one private serial queue, never on
/// the main thread, as Apple requires. The UI talks to it only through the async methods below.
final class CameraService: NSObject, @unchecked Sendable {

    /// Read by the preview layer on the main thread; configured only on `queue`.
    let session = AVCaptureSession()
    let events: AsyncStream<CameraEvent>
    /// Focus peaking and histogram, fed by the video data output.
    let analyzer = FrameAnalyzer()

    private let queue = DispatchQueue(label: "app.lucent.camera.session", qos: .userInitiated)
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let analysisQueue = DispatchQueue(label: "app.lucent.camera.analysis", qos: .userInitiated)
    private let eventSink: AsyncStream<CameraEvent>.Continuation

    // Touched only on `queue`.
    private var input: AVCaptureDeviceInput?
    /// The sensor crop of the chosen lens option: 1, or 2 for "8×".
    private var currentZoom: Double = 1
    /// The lens option the user chose ("<uniqueID>" or "<uniqueID>#2"). In video the back lenses
    /// are reached through the virtual camera, so this is kept separately from the attached device.
    private var chosenLensID = ""
    /// Where the user last tapped to focus (device coordinates), kept while the picture moves.
    private var tappedPoint: CGPoint?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var inFlight: [Int64: PhotoCaptureDelegate] = [:]
    private var observers: [NSObjectProtocol] = []
    private var pressureObservation: NSKeyValueObservation?
    private var focusObservations: [NSKeyValueObservation] = []
    private var subjectAreaObserver: NSObjectProtocol?
    private var meterTimer: DispatchSourceTimer?
    private var lastReading: ExposureReading?
    private var isConfigured = false
    private var manualFocus = false
    private var manualExposure = false
    private var format: CaptureFormat = .heif
    private var formats: [CaptureFormat] = [.heif]

    // Video (touched only on `queue`)
    private let movieOutput = AVCaptureMovieFileOutput()
    private var audioInput: AVCaptureDeviceInput?
    private var mode: CaptureMode = .photo
    private var appliedVideo: VideoSettings?
    /// What the person asked for; each lens is checked against this, not the last lens's result.
    private var requestedVideo = VideoSettings()
    private var videoNotes: [VideoNote] = []
    private var recordingDelegate: MovieRecordingDelegate?

    override init() {
        let (stream, continuation) = AsyncStream.makeStream(of: CameraEvent.self, bufferingPolicy: .bufferingNewest(16))
        events = stream
        eventSink = continuation
        super.init()
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        if let subjectAreaObserver { NotificationCenter.default.removeObserver(subjectAreaObserver) }
        meterTimer?.cancel()
        eventSink.finish()
    }

    // MARK: - Permission

    static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }

    /// Asked the first time video mode opens. Without it, videos are recorded silently.
    static func requestMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    // MARK: - Lenses

    /// The back physical lenses, ultra wide first, then the front camera.
    func availableLenses() -> [LensOption] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera],
            mediaType: .video, position: .back)
        let devices = discovery.devices
        let mainFocal = devices.first { $0.deviceType == .builtInWideAngleCamera }.flatMap(Self.focalLength)

        var lenses = devices.flatMap { device -> [LensOption] in
            let focal = Self.focalLength(device)
            let kind: String
            let name: String
            let label: String
            switch device.deviceType {
            case .builtInUltraWideCamera:
                kind = "ultraWide"; name = "Ultra Wide"; label = "0.5×"
            case .builtInTelephotoCamera:
                kind = "telephoto"; name = "Telephoto"
                if let focal, let mainFocal, mainFocal > 0 {
                    label = "\(Int((focal / mainFocal).rounded()))×"
                } else {
                    label = "Tele"
                }
            default:
                kind = "wide"; name = "Main"; label = "1×"
            }
            let lens = LensOption(
                id: device.uniqueID, kind: kind, label: label, name: name,
                focalLength35mm: focal, fNumber: Double(device.lensAperture),
                minFocusDistanceMm: device.minimumFocusDistance > 0 ? device.minimumFocusDistance : nil)
            // A 48 MP telephoto also offers its 2× sensor crop (12 MP, no upscaling): 8× on iPhone 17 Pro.
            guard device.deviceType == .builtInTelephotoCamera, Self.hasQuadSensor(device),
                  device.activeFormat.videoMaxZoomFactor >= 2 else { return [lens] }
            let crop = LensOption(
                id: device.uniqueID + "#2", kind: kind,
                label: Int(label.dropLast()).map { "\($0 * 2)×" } ?? "Tele 2×",
                name: "Telephoto 2× crop",
                focalLength35mm: focal.map { $0 * 2 }, fNumber: Double(device.lensAperture),
                minFocusDistanceMm: lens.minFocusDistanceMm, zoom: 2)
            return [lens, crop]
        }
        .sorted { (order($0.kind), $0.zoom) < (order($1.kind), $1.zoom) }

        // The front camera. Its formats, ranges and focus abilities are read from the device
        // when it is attached, exactly like a back lens, so nothing is assumed about it here.
        if let front = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) {
            lenses.append(LensOption(
                id: front.uniqueID, kind: "front", label: "Front", name: "Front",
                focalLength35mm: Self.focalLength(front), fNumber: Double(front.lensAperture),
                minFocusDistanceMm: front.minimumFocusDistance > 0 ? front.minimumFocusDistance : nil))
        }
        return lenses
    }

    // MARK: - Session lifecycle

    /// Builds the session with the given lens, starts it, and returns what that lens offers.
    func start(lensID: String) async throws -> LensSetup {
        try await onQueue { [self] in
            if !isConfigured {
                session.beginConfiguration()
                defer { session.commitConfiguration() }
                session.sessionPreset = .photo
                if !session.outputs.contains(photoOutput) {
                    guard session.canAddOutput(photoOutput) else { throw CameraError.cannotAddOutput }
                    session.addOutput(photoOutput)
                }
                photoOutput.maxPhotoQualityPrioritization = .quality
                // Live frames for focus peaking and the histogram. Viewfinder only.
                // Other apps' music keeps playing when the microphone is connected for video (iOS 18).
                session.configuresApplicationAudioSessionToMixWithOthers = true
                if !session.outputs.contains(videoOutput) && session.canAddOutput(videoOutput) {
                    videoOutput.alwaysDiscardsLateVideoFrames = true
                    // Preview-sized frames, not full 4K: the tools only need viewfinder detail,
                    // and this keeps peaking and false colour light at 60 and 120 fps.
                    videoOutput.automaticallyConfiguresOutputBufferDimensions = false
                    videoOutput.deliversPreviewSizedOutputBuffers = true
                    videoOutput.videoSettings = [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                    ]
                    videoOutput.setSampleBufferDelegate(analyzer, queue: analysisQueue)
                    session.addOutput(videoOutput)
                }
                chosenLensID = lensID
                try attachLens(id: lensID)
                observeSession()
                startMeterTimer()
                isConfigured = true
            }
            if mode == .photo {
                refreshFormats()
                applyPhotoSize()
            }
            if !session.isRunning { session.startRunning() }
            return lensSetup()
        }
    }

    func stop() async {
        try? await onQueue { [self] in
            if session.isRunning { session.stopRunning() }
        }
    }

    func resume() async {
        try? await onQueue { [self] in
            if isConfigured && !session.isRunning { session.startRunning() }
        }
    }

    /// Switches to another physical lens and returns what it offers. The preview blanks
    /// briefly while the session reconfigures. The new lens starts fully automatic.
    func selectLens(id: String) async throws -> LensSetup {
        try await onQueue { [self] in
            chosenLensID = id
            let wantedDevice = String(id.split(separator: "#").first ?? Substring(id))
            let virtual = mode == .video ? Self.virtualBackCamera() : nil
            let viaVirtual = virtual.flatMap { virtualZoom(for: id, on: $0) } != nil
            if viaVirtual, let virtual, input?.device.uniqueID == virtual.uniqueID {
                // Video on the back lenses: one camera, so changing lens is a smooth zoom and
                // works while recording (as in Apple's Camera).
                applyZoom(animated: true)
            } else if viaVirtual, let virtual {
                // From the front camera to a back lens in video.
                session.beginConfiguration()
                do {
                    try attachLens(id: virtual.uniqueID)
                    session.commitConfiguration()
                } catch {
                    session.commitConfiguration()
                    throw error
                }
                _ = applyVideoFormat(requestedVideo)
                applyZoom()
            } else if input?.device.uniqueID == wantedDevice {
                // Same camera, other crop (4× and 8×): only the zoom and the photo size change.
                currentZoom = LensOption.zoom(fromID: id)
                applyZoom()
                if mode == .photo {
                    refreshFormats()
                    applyPhotoSize()
                }
            } else {
                session.beginConfiguration()
                do {
                    try attachLens(id: id)
                    session.commitConfiguration()
                    // Each lens has its own video formats, so the recording settings are applied afresh.
                    if mode == .video { _ = applyVideoFormat(requestedVideo); applyZoom() }
                } catch {
                    session.commitConfiguration()
                    throw error
                }
                if mode == .photo {
                    refreshFormats()
                    applyPhotoSize()
                }
            }
            return lensSetup()
        }
    }

    // MARK: - Video

    /// Switches between photo and video. Video uses the lens's own video format at the chosen
    /// resolution and frame rate; the lens returns to automatic, as when changing lenses.
    func setMode(_ newMode: CaptureMode, video: VideoSettings, audio: Bool) async throws -> LensSetup {
        try await onQueue { [self] in
            if newMode == .video {
                if let virtual = Self.virtualBackCamera(), input?.device.position == .back,
                   input?.device.uniqueID != virtual.uniqueID, virtualZoom(for: chosenLensID, on: virtual) != nil {
                    session.beginConfiguration()
                    defer { session.commitConfiguration() }
                    try attachLens(id: virtual.uniqueID)
                }
                try enterVideoMode(video, audio: audio)
            } else {
                try enterPhotoMode()
                if input?.device.isVirtualDevice == true, !chosenLensID.isEmpty {
                    // Photos use the chosen physical lens, as always.
                    session.beginConfiguration()
                    defer { session.commitConfiguration() }
                    try attachLens(id: chosenLensID)
                }
            }
            mode = newMode
            // A new format resets the zoom to 1, so the 8× crop is applied again.
            applyZoom()
            if newMode == .photo {
                refreshFormats()
                applyPhotoSize()
            }
            return lensSetup()
        }
    }

    /// Starts writing a movie. Progress arrives as `.recordingStarted` / `.recordingFinished`.
    func startRecording() async {
        try? await onQueue { [self] in
            guard mode == .video, !movieOutput.isRecording else { return }
            if let connection = movieOutput.connection(with: .video), let rotation {
                // Upright in the file whichever way the phone is held when recording starts.
                let angle = rotation.videoRotationAngleForHorizonLevelCapture
                if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
            }
            // Make, model and app, so Photos shows the camera, as for the Camera app's videos.
            movieOutput.metadata = Self.movieMetadata()
            // Written where it survives a crash, so an unfinished recording can be recovered.
            let url = RecordingFolder.url.appendingPathComponent("Recording-\(UUID().uuidString).mov")
            let sink = eventSink
            let delegate = MovieRecordingDelegate(
                onStart: { sink.yield(.recordingStarted) },
                onFinish: { file, problem in sink.yield(.recordingFinished(file, problem)) })
            recordingDelegate = delegate
            movieOutput.startRecording(to: url, recordingDelegate: delegate)
        }
    }

    /// Mutes or unmutes the microphone in the recording; works while recording. Video keeps
    /// recording either way, and the muted stretch plays back as silence.
    func setMicrophoneMuted(_ muted: Bool) async {
        try? await onQueue { [self] in
            guard let connection = movieOutput.connection(with: .audio) else { return }
            connection.isEnabled = !muted
        }
    }

    func stopRecording() async {
        try? await onQueue { [self] in
            if movieOutput.isRecording { movieOutput.stopRecording() }
        }
    }

    /// Puts Lucent's settings on the Camera Control button (iPhone 16 and later), replacing any
    /// from the previous lens. Returns false on iPhones without the button.
    @discardableResult
    func installControls(_ controls: CameraControls) async -> Bool {
        (try? await onQueue { [self] in
            guard session.supportsControls else { return false }
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            // The session needs a controls delegate before it accepts controls.
            session.setControlsDelegate(controls, queue: controls.queue)
            for control in session.controls { session.removeControl(control) }
            for control in controls.controls.prefix(session.maxControlsCount) where session.canAddControl(control) {
                session.addControl(control)
            }
            return !session.controls.isEmpty
        }) ?? false
    }

    /// Chooses the capture format. Returns the format actually in effect (HEIF if the lens
    /// cannot do the one asked for). Switching ProRAW on or off reconfigures the photo output.
    func setFormat(_ requested: CaptureFormat) async -> CaptureFormat {
        (try? await onQueue { [self] in
            let next = formats.contains(requested) ? requested : .heif
            guard next != format else { return format }
            format = next
            setProRAW(format == .proRaw)
            return format
        }) ?? .heif
    }

    // MARK: - Focus

    /// Locks the lens at a position from 0 (closest) to 1 (farthest). This is a lens position,
    /// not a distance: iOS does not report focus distance in metres.
    func setManualFocus(lensPosition: Float) async {
        try? await withDevice { [self] device in
            guard device.isLockingFocusWithCustomLensPositionSupported else { return }
            device.setFocusModeLocked(lensPosition: min(max(lensPosition, 0), 1), completionHandler: nil)
            manualFocus = true
        }
    }

    /// Continuous autofocus at the centre. Leaves exposure alone.
    func setContinuousAutoFocus() async {
        try? await withDevice { [self] device in
            resetFocus(device)
        }
    }

    /// Focuses at a point (0–1 device coordinates), as when the user taps the viewfinder.
    /// Also meters there, unless exposure is manual.
    func focus(at devicePoint: CGPoint) async {
        try? await withDevice { [self] device in
            if device.isFocusPointOfInterestSupported && device.isFocusModeSupported(.autoFocus) {
                device.focusPointOfInterest = devicePoint
                device.focusMode = .autoFocus
                tappedPoint = devicePoint
            }
            if !manualExposure && device.isExposurePointOfInterestSupported
                && device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposurePointOfInterest = devicePoint
                device.exposureMode = .continuousAutoExposure
            }
            device.isSubjectAreaChangeMonitoringEnabled = true
            manualFocus = false
        }
    }

    // MARK: - Exposure and white balance

    /// Sets ISO and shutter together (iOS has no way to set one alone). Values are clamped to
    /// what the active lens allows.
    func setCustomExposure(iso: Double, shutterSeconds: Double) async {
        try? await withDevice { [self] device in
            guard device.isExposureModeSupported(.custom) else { return }
            let format = device.activeFormat
            let isoValue = min(max(Float(iso), format.minISO), format.maxISO)
            let seconds = min(max(shutterSeconds, format.minExposureDuration.seconds), format.maxExposureDuration.seconds)
            device.setExposureModeCustom(
                duration: CMTime(seconds: seconds, preferredTimescale: 1_000_000_000),
                iso: isoValue,
                completionHandler: nil)
            manualExposure = true
        }
    }

    func setAutoExposure() async {
        try? await withDevice { [self] device in
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            manualExposure = false
        }
    }

    /// Exposure compensation in EV. Only affects automatic exposure.
    func setExposureBias(ev: Double) async {
        try? await withDevice { device in
            let bias = min(max(Float(ev), device.minExposureTargetBias), device.maxExposureTargetBias)
            device.setExposureTargetBias(bias, completionHandler: nil)
        }
    }

    /// Locks white balance at a colour temperature. The camera takes RGB gains, so the Kelvin
    /// value is converted with Apple's own conversion and the gains are kept within range.
    func setWhiteBalance(kelvin: Double) async {
        try? await withDevice { device in
            guard device.isLockingWhiteBalanceWithCustomDeviceGainsSupported else { return }
            let target = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: Float(kelvin), tint: 0)
            var gains = device.deviceWhiteBalanceGains(for: target)
            let maxGain = device.maxWhiteBalanceGain
            gains.redGain = min(max(gains.redGain, 1), maxGain)
            gains.greenGain = min(max(gains.greenGain, 1), maxGain)
            gains.blueGain = min(max(gains.blueGain, 1), maxGain)
            device.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
        }
    }

    /// Backlit Portrait: weight automatic exposure towards faces. When off, iOS decides for
    /// itself (its default behaviour).
    func setFaceDrivenExposure(_ forced: Bool) async {
        try? await withDevice { device in
            device.automaticallyAdjustsFaceDrivenAutoExposureEnabled = !forced
            if forced { device.isFaceDrivenAutoExposureEnabled = true }
        }
    }

    func setAutoWhiteBalance() async {
        try? await withDevice { device in
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }
        }
    }

    // MARK: - Capture

    /// Takes one photo in the current format: HEIF, or RAW/ProRAW (DNG) plus HEIF.
    /// With manual exposure, `prioritizeSpeed` asks iOS for its lightest processing, so the
    /// photo stays as close as possible to the ISO and shutter you set.
    func capturePhoto(prioritizeSpeed: Bool) async throws -> CapturedPhoto {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<CapturedPhoto, Error>) in
            queue.async { [self] in
                let codec: AVVideoCodecType = photoOutput.availablePhotoCodecTypes.contains(.hevc) ? .hevc : .jpeg
                let processedFormat: [String: Any] = [AVVideoCodecKey: codec]
                let rawTypes = photoOutput.availableRawPhotoPixelFormatTypes
                let rawType: OSType?
                switch format {
                case .heif: rawType = nil
                case .raw: rawType = rawTypes.first { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }
                case .proRaw: rawType = rawTypes.first { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }
                }

                let settings: AVCapturePhotoSettings
                if let rawType {
                    settings = AVCapturePhotoSettings(rawPixelFormatType: rawType, processedFormat: processedFormat)
                } else {
                    settings = AVCapturePhotoSettings(format: processedFormat)
                }
                // Bayer RAW only accepts speed priority, so it is chosen once, before anything else.
                let isBayerRAW = format == .raw && rawType != nil
                settings.photoQualityPrioritization = (prioritizeSpeed || isBayerRAW) ? .speed : .balanced
                settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions
                if isBayerRAW, let device = input?.device, let small = Self.smallestPhotoSize(device) {
                    // Plain RAW: 12 MP, set on this photo only.
                    settings.maxPhotoDimensions = small
                }

                if let connection = photoOutput.connection(with: .video), let rotation {
                    let angle = rotation.videoRotationAngleForHorizonLevelCapture
                    if connection.isVideoRotationAngleSupported(angle) {
                        connection.videoRotationAngle = angle
                    }
                }

                let id = settings.uniqueID
                let once = ResumeOnce(continuation)
                let delegate = PhotoCaptureDelegate { [weak self] result in
                    if let self {
                        self.queue.async { self.inFlight[id] = nil }
                    }
                    once.resume(with: result)
                }
                inFlight[id] = delegate
                AppLog.info("Photo capture: \(format.label), \(settings.maxPhotoDimensions.width)×\(settings.maxPhotoDimensions.height), raw type \(rawType.map { String($0) } ?? "none")", .photo)
                photoOutput.capturePhoto(with: settings, delegate: delegate)
                // Never leave the shutter disabled: give up after 20 s if iOS sends nothing back.
                queue.asyncAfter(deadline: .now() + 20) { [weak self] in
                    if once.resume(with: .failure(CameraError.captureTimedOut)) {
                        AppLog.error("Photo capture timed out after 20 s (format \(self?.format.label ?? "?"))", .photo)
                        self?.inFlight[id] = nil
                    }
                }
            }
        }
    }

    // MARK: - Private (all on `queue`)

    private static func movieMetadata() -> [AVMetadataItem] {
        func item(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value as NSString
            return item
        }
        return [
            item(.quickTimeMetadataMake, "Apple"),
            item(.quickTimeMetadataModel, DeviceName.marketingName),
            item(.quickTimeMetadataSoftware, "Lensora \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? LucentCore.shared.version)"),
        ]
    }

    private func lensSetup() -> LensSetup {
        let video = mode == .video
            ? appliedVideo.map {
                VideoSetup(applied: $0, options: currentVideoOptions(), notes: videoNotes,
                           monitoring: session.outputs.contains(videoOutput))
            }
            : nil
        return LensSetup(ranges: currentRanges(), formats: mode == .photo ? formats : [.heif],
                         format: mode == .photo ? format : .heif, video: video)
    }

    private func enterPhotoMode() throws {
        if movieOutput.isRecording { movieOutput.stopRecording() }
        session.beginConfiguration()
        if session.outputs.contains(movieOutput) { session.removeOutput(movieOutput) }
        if let audioInput {
            session.removeInput(audioInput)
            self.audioInput = nil
        }
        // Photos use the wide (P3) colour iOS picks automatically, as before video existed.
        session.automaticallyConfiguresCaptureDeviceForWideColor = true
        session.sessionPreset = .photo
        if !session.outputs.contains(photoOutput) {
            guard session.canAddOutput(photoOutput) else {
                session.commitConfiguration()
                throw CameraError.cannotAddOutput
            }
            session.addOutput(photoOutput)
        }
        setAnalysisAttached(true)
        session.commitConfiguration()
        configureAnalysisPixelFormat()
        // Read formats only after the commit, so the photo output reports this lens's options.
        photoOutput.maxPhotoQualityPrioritization = .quality
        appliedVideo = nil
        videoNotes = []
        if let device = input?.device, (try? device.lockForConfiguration()) != nil {
            resetFocus(device)
            resetExposure(device)
            device.unlockForConfiguration()
        }
        lastReading = nil
        eventSink.yield(.focusReturnedToAuto)
        refreshFormats()
        applyPhotoSize()
    }

    private func enterVideoMode(_ wanted: VideoSettings, audio: Bool) throws {
        session.beginConfiguration()
        // Stills are not taken while filming, so the photo pipeline steps aside.
        if session.outputs.contains(photoOutput) { session.removeOutput(photoOutput) }
        if !session.outputs.contains(movieOutput) {
            guard session.canAddOutput(movieOutput) else {
                // Put photo mode back exactly as it was.
                if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
                session.commitConfiguration()
                AppLog.error("movie output could not be added", .video)
                throw CameraError.cannotRecord
            }
            session.addOutput(movieOutput)
            // A crash or forced quit loses at most the last few seconds (see recovery at launch).
            movieOutput.movieFragmentInterval = CMTime(value: 5, timescale: 1)
        }
        if audio, audioInput == nil, let mic = AVCaptureDevice.default(for: .audio),
           let micInput = try? AVCaptureDeviceInput(device: mic), session.canAddInput(micInput) {
            session.addInput(micInput)
            // Stereo from the built-in microphones where the iPhone supports it (iPhone XS and later).
            if micInput.isMultichannelAudioModeSupported(.stereo) {
                micInput.multichannelAudioMode = .stereo
            }
            audioInput = micInput
        } else if !audio, let audioInput {
            session.removeInput(audioInput)
            self.audioInput = nil
        }
        // Lucent chooses the colour space itself (SDR, HDR or Log) instead of iOS choosing.
        session.automaticallyConfiguresCaptureDeviceForWideColor = false
        session.sessionPreset = .inputPriority
        session.commitConfiguration()
        // Format, codec and stabilisation are chosen once the recorder is connected.
        requestedVideo = wanted
        _ = applyVideoFormat(wanted)
    }

    /// Checks the request against this lens with the shared rules, applies the result (format,
    /// colour space, locked frame rate, stabilisation, codec) and records every setting that had
    /// to change. Nothing is changed silently.
    private func applyVideoFormat(_ wanted: VideoSettings) -> VideoSettings {
        guard let device = input?.device else { return wanted }
        let modes = Self.modes(device)
        guard !modes.isEmpty else {
            AppLog.error("lens reports no usable video formats", .video)
            videoNotes = [VideoNote(setting: "Video", requested: wanted.summary, applied: "none",
                                    reason: "This lens reports no recordable video formats.")]
            appliedVideo = wanted
            return wanted
        }

        // Pass 1 settles size, frame rate and range, assuming every codec is possible.
        let broad = VideoOptions(modes: modes, stabilization: StabilizationChoice.allCases,
                                 codecs: VideoCodecChoice.allCases)
        let planned = VideoSettings(VideoRules.shared.resolve(requested: wanted.choice, caps: broad.capabilities).applied)

        // iOS cannot run ProRes alongside the live-frame output, so it is detached first.
        setAnalysisAttachedCommitted(planned.codec != .prores)
        var formatSet = setFormat(device, planned)

        // Pass 2 uses what the recorder really offers for this exact format.
        let exact = VideoOptions(modes: modes, stabilization: Self.stabilization(device.activeFormat),
                                 codecs: currentCodecs())
        let result = VideoRules.shared.resolve(requested: wanted.choice, caps: exact.capabilities)
        let applied = VideoSettings(result.applied)
        videoNotes = result.adjustments.map {
            VideoNote(setting: $0.setting, requested: $0.requested, applied: $0.applied, reason: $0.reason)
        }
        if applied.codec != .prores { setAnalysisAttachedCommitted(true) }
        if applied.resolution != planned.resolution || applied.fps != planned.fps || applied.range != planned.range {
            // ProRes turned out to be unavailable, so Log fell back to SDR: use that format instead.
            formatSet = setFormat(device, applied)
        }
        if !formatSet {
            // Do not claim settings the camera did not take.
            videoNotes.append(VideoNote(setting: "Video format", requested: applied.summary, applied: "unchanged",
                                        reason: "The camera could not be configured. Switch to PHOTO and back to retry."))
        }

        if let connection = movieOutput.connection(with: .video) {
            if connection.isVideoStabilizationSupported {
                connection.preferredVideoStabilizationMode = applied.stabilization.mode
            }
            if movieOutput.availableVideoCodecTypes.contains(applied.codec.codec) {
                movieOutput.setOutputSettings([AVVideoCodecKey: applied.codec.codec], for: connection)
            }
        }
        configureAnalysisPixelFormat()
        AppLog.info("video format \(applied.summary) range=\(applied.range.rawValue) stab=\(applied.stabilization.rawValue) codec=\(applied.codec.rawValue) changes=\(self.videoNotes.count)", .video)
        appliedVideo = applied
        lastReading = nil
        eventSink.yield(.focusReturnedToAuto)
        return applied
    }

    /// Sets the device format, colour space and locked frame rate. False if it could not.
    @discardableResult
    private func setFormat(_ device: AVCaptureDevice, _ settings: VideoSettings) -> Bool {
        guard let format = Self.videoFormat(device, settings.resolution, settings.fps, settings.range),
              (try? device.lockForConfiguration()) != nil else {
            AppLog.error("could not set the video format", .video)
            return false
        }
        device.activeFormat = format
        if format.supportedColorSpaces.contains(settings.range.colorSpace) {
            device.activeColorSpace = settings.range.colorSpace
        }
        let frame = CMTime(value: 1, timescale: CMTimeScale(settings.fps))
        device.activeVideoMinFrameDuration = frame
        device.activeVideoMaxFrameDuration = frame
        resetFocus(device)
        resetExposure(device)
        device.unlockForConfiguration()
        return true
    }

    /// Adds or removes the live-frame output (peaking, histogram, false colour, looks).
    /// Call inside a configuration block.
    private func setAnalysisAttached(_ attached: Bool) {
        let isAttached = session.outputs.contains(videoOutput)
        if attached && !isAttached && session.canAddOutput(videoOutput) {
            session.addOutput(videoOutput)
        } else if !attached && isAttached {
            session.removeOutput(videoOutput)
        }
    }

    private func setAnalysisAttachedCommitted(_ attached: Bool) {
        guard session.outputs.contains(videoOutput) != attached else { return }
        session.beginConfiguration()
        setAnalysisAttached(attached)
        session.commitConfiguration()
    }

    /// 8-bit frames suit every tool; if this format cannot deliver them, its 10-bit frames are
    /// used (the histogram reads both).
    private func configureAnalysisPixelFormat() {
        guard session.outputs.contains(videoOutput) else { return }
        let available = videoOutput.availableVideoPixelFormatTypes
        let preferred: [OSType] = [
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
        ]
        if let pick = preferred.first(where: available.contains) ?? available.first {
            videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: pick]
        }
    }

    private func currentVideoOptions() -> VideoOptions {
        guard let device = input?.device else {
            return VideoOptions(modes: [], stabilization: [.off], codecs: [.h264])
        }
        return VideoOptions(modes: Self.modes(device),
                            stabilization: Self.stabilization(device.activeFormat),
                            codecs: currentCodecs())
    }

    private static func stabilization(_ format: AVCaptureDevice.Format) -> [StabilizationChoice] {
        StabilizationChoice.allCases.filter { $0 == .off || format.isVideoStabilizationModeSupported($0.mode) }
    }

    private func currentCodecs() -> [VideoCodecChoice] {
        let available = movieOutput.availableVideoCodecTypes
        let codecs = VideoCodecChoice.allCases.filter { available.contains($0.codec) }
        return codecs.isEmpty ? [.h264] : codecs
    }

    /// Every size and frame rate the lens records, with the dynamic ranges available at each.
    private static func modes(_ device: AVCaptureDevice) -> [VideoModeOption] {
        var result: [VideoModeOption] = []
        for resolution in VideoResolution.allCases {
            for fps in VideoSettings.frameRates {
                let ranges = DynamicRange.allCases.filter { videoFormat(device, resolution, fps, $0) != nil }
                if !ranges.isEmpty { result.append(VideoModeOption(resolution: resolution, fps: fps, ranges: ranges)) }
            }
        }
        return result
    }

    /// The format for this size, frame rate and range: 8-bit 4:2:0 for SDR (video range
    /// preferred), 10-bit 4:2:0 with the matching colour space for HDR (HLG) and Apple Log.
    private static func videoFormat(_ device: AVCaptureDevice, _ resolution: VideoResolution, _ fps: Int,
                                    _ range: DynamicRange) -> AVCaptureDevice.Format? {
        let videoRange = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let fullRange = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        let tenBit = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        let matching = device.formats.filter { format in
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let pixels = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            guard size.width == resolution.width, size.height == resolution.height,
                  format.videoSupportedFrameRateRanges.contains(where: {
                      $0.minFrameRate <= Double(fps) && Double(fps) <= $0.maxFrameRate
                  }) else { return false }
            if range.isTenBit {
                return pixels == tenBit && format.supportedColorSpaces.contains(range.colorSpace)
            }
            return pixels == videoRange || pixels == fullRange
        }
        if range.isTenBit { return matching.first }
        return matching.first { CMFormatDescriptionGetMediaSubType($0.formatDescription) == videoRange }
            ?? matching.first
    }

    private func attachLens(id: String) throws {
        let deviceID = String(id.split(separator: "#").first ?? Substring(id))
        guard let device = AVCaptureDevice(uniqueID: deviceID) else { throw CameraError.noCamera }
        currentZoom = LensOption.zoom(fromID: id)
        let newInput = try AVCaptureDeviceInput(device: device)
        let oldInput = input
        if let oldInput { session.removeInput(oldInput) }
        guard session.canAddInput(newInput) else {
            if let oldInput, session.canAddInput(oldInput) { session.addInput(oldInput) }
            throw CameraError.cannotAddInput
        }
        session.addInput(newInput)
        input = newInput
        rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        observePressure(on: device)
        observeFocus(on: device)
        // Every lens starts fully automatic; manual settings are per lens.
        if (try? device.lockForConfiguration()) != nil {
            resetFocus(device)
            resetExposure(device)
            device.unlockForConfiguration()
        }
        applyZoom()
        lastReading = nil
        eventSink.yield(.focusReturnedToAuto)
    }

    private func currentRanges() -> ControlRanges {
        guard let device = input?.device else {
            return ControlRanges(iso: nil, shutterSeconds: nil, exposureBias: 0...0, customWhiteBalance: false)
        }
        let format = device.activeFormat
        let custom = device.isExposureModeSupported(.custom)
        let minBias = Double(device.minExposureTargetBias)
        let maxBias = Double(device.maxExposureTargetBias)
        return ControlRanges(
            iso: custom ? Double(format.minISO)...Double(format.maxISO) : nil,
            shutterSeconds: custom ? format.minExposureDuration.seconds...maxShutter(format) : nil,
            exposureBias: minBias...max(minBias, maxBias),
            customWhiteBalance: device.isLockingWhiteBalanceWithCustomDeviceGainsSupported)
    }

    /// In video the shutter cannot stay open longer than one frame (1/30 s at 30 fps).
    private func maxShutter(_ format: AVCaptureDevice.Format) -> Double {
        let longest = format.maxExposureDuration.seconds
        guard let fps = appliedVideo?.fps else { return longest }
        return max(format.minExposureDuration.seconds, min(longest, 1 / Double(fps)))
    }

    /// Must be called with the device locked for configuration.
    private func resetFocus(_ device: AVCaptureDevice) {
        tappedPoint = nil
        let centre = CGPoint(x: 0.5, y: 0.5)
        if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = centre }
        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
        if !manualExposure && device.isExposurePointOfInterestSupported {
            device.exposurePointOfInterest = centre
        }
        device.isSubjectAreaChangeMonitoringEnabled = false
        manualFocus = false
    }

    /// Must be called with the device locked for configuration.
    private func resetExposure(_ device: AVCaptureDevice) {
        if device.isExposurePointOfInterestSupported { device.exposurePointOfInterest = CGPoint(x: 0.5, y: 0.5) }
        if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
        device.setExposureTargetBias(0, completionHandler: nil)
        if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
            device.whiteBalanceMode = .continuousAutoWhiteBalance
        }
        manualExposure = false
    }

    private func observeFocus(on device: AVCaptureDevice) {
        // Each observer reports both values; no closure is shared between them.
        focusObservations = [
            device.observe(\.lensPosition, options: [.new]) { [weak self] device, _ in
                self?.eventSink.yield(.focus(lensPosition: device.lensPosition, adjusting: device.isAdjustingFocus))
            },
            device.observe(\.isAdjustingFocus, options: [.new]) { [weak self] device, _ in
                self?.eventSink.yield(.focus(lensPosition: device.lensPosition, adjusting: device.isAdjustingFocus))
            },
        ]

        if let subjectAreaObserver { NotificationCenter.default.removeObserver(subjectAreaObserver) }
        // After a tap-to-focus, return to continuous autofocus when the scene changes.
        subjectAreaObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureDevice.subjectAreaDidChangeNotification, object: device, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            queue.async {
                guard let device = self.input?.device, !self.manualFocus, device.focusMode == .autoFocus else { return }
                if (try? device.lockForConfiguration()) != nil {
                    // Keep following the tapped subject. Jumping back to the centre made the
                    // telephoto refocus on whatever was there (often something too close), as
                    // every small hand movement at 4× counts as a scene change.
                    if let point = self.tappedPoint, device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusPointOfInterest = point
                        device.focusMode = .continuousAutoFocus
                    } else {
                        self.resetFocus(device)
                        self.eventSink.yield(.focusReturnedToAuto)
                    }
                    device.unlockForConfiguration()
                }
            }
        }
    }

    /// Reads ISO, shutter, meter offset and colour temperature ten times a second and reports
    /// changes. Polling keeps the event rate fixed however fast the camera adjusts.
    private func startMeterTimer() {
        guard meterTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.readMeter() }
        timer.resume()
        meterTimer = timer
    }

    private func readMeter() {
        guard session.isRunning, let device = input?.device else { return }
        let kelvin = Double(device.temperatureAndTintValues(for: device.deviceWhiteBalanceGains).temperature)
        let reading = ExposureReading(
            iso: Double(device.iso),
            shutterSeconds: device.exposureDuration.seconds,
            meterOffset: Double(device.exposureTargetOffset),
            kelvin: kelvin)
        if reading != lastReading {
            lastReading = reading
            eventSink.yield(.exposure(reading))
        }
        if mode == .video {
            // Microphone level in dBFS (0 = loudest), nil when no microphone is connected.
            let channel = movieOutput.connection(with: .audio)?.audioChannels.first
            let level = channel.map { Double($0.averagePowerLevel) }
            eventSink.yield(.audioLevel(level))
        }
    }

    /// The photo output always allows the largest size the lens offers (48 MP on all three
    /// iPhone 17 Pro back lenses). Plain RAW asks for 12 MP per photo instead (see capture).
    private func applyPhotoSize() {
        guard let device = input?.device else { return }
        let sizes = device.activeFormat.supportedMaxPhotoDimensions
        let area = { (d: CMVideoDimensions) in Int(d.width) * Int(d.height) }
        guard let largest = sizes.max(by: { area($0) < area($1) }) else { return }
        if currentZoom > 1 {
            // The crop holds 1/zoom² of the sensor: save it at that size, never upscaled.
            let cropArea = Double(area(largest)) / (currentZoom * currentZoom)
            let fitting = sizes.filter { Double(area($0)) <= cropArea * 1.05 }.max(by: { area($0) < area($1) })
            photoOutput.maxPhotoDimensions = fitting ?? largest
        } else {
            photoOutput.maxPhotoDimensions = largest
        }
    }

    /// The zoom of the current crop option (1 = none), applied to the attached camera.
    private func applyZoom(animated: Bool = false) {
        guard let device = input?.device, (try? device.lockForConfiguration()) != nil else { return }
        defer { device.unlockForConfiguration() }
        let wanted: CGFloat
        if device.isVirtualDevice, let zoom = virtualZoom(for: chosenLensID, on: device) {
            wanted = zoom
        } else {
            wanted = CGFloat(currentZoom)
        }
        // iOS raises an exception (a crash) for any zoom outside minAvailable…maxAvailable. The
        // available maximum can be lower than the format's (for example in 4K, or when the phone
        // is warm), so it is the limit used, never the format's.
        let upper = min(device.maxAvailableVideoZoomFactor, device.activeFormat.videoMaxZoomFactor)
        let clamped = min(max(wanted, device.minAvailableVideoZoomFactor), upper)
        if animated {
            // 4 stops a second: 1× to 8× in about 0.75 s, 0.5× to 8× in about 1 s. Slow enough to
            // see the handover between lenses as a glide, not a jump.
            if device.isRampingVideoZoom { device.cancelVideoZoomRamp() }
            device.ramp(toVideoZoomFactor: clamped, withRate: 4)
        } else {
            device.videoZoomFactor = clamped
        }
    }

    /// The back camera that combines the lenses (ultra wide, wide, telephoto), if this iPhone has one.
    private static func virtualBackCamera() -> AVCaptureDevice? {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera],
            mediaType: .video, position: .back).devices.first
    }

    /// The zoom on the virtual camera that shows a lens option: the lens's own switch-over point,
    /// times its crop (8× = telephoto × 2). nil if the virtual camera does not include that lens.
    private func virtualZoom(for lensID: String, on virtual: AVCaptureDevice) -> CGFloat? {
        let physical = String(lensID.split(separator: "#").first ?? Substring(lensID))
        let rank: (AVCaptureDevice) -> Int = { device in
            switch device.deviceType {
            case .builtInUltraWideCamera: return 0
            case .builtInWideAngleCamera: return 1
            default: return 2
            }
        }
        let lenses = virtual.constituentDevices.sorted { rank($0) < rank($1) }
        guard let index = lenses.firstIndex(where: { $0.uniqueID == physical }) else { return nil }
        let switchOvers = virtual.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) }
        let base: CGFloat = index == 0 ? 1 : (index - 1 < switchOvers.count ? switchOvers[index - 1] : 1)
        return base * CGFloat(LensOption.zoom(fromID: lensID))
    }

    /// True for a 48 MP sensor (any format with a photo size of at least 40 MP).
    private static func hasQuadSensor(_ device: AVCaptureDevice) -> Bool {
        device.formats.contains { format in
            format.supportedMaxPhotoDimensions.contains { Int($0.width) * Int($0.height) >= 40_000_000 }
        }
    }

    private static func smallestPhotoSize(_ device: AVCaptureDevice) -> CMVideoDimensions? {
        device.activeFormat.supportedMaxPhotoDimensions.min {
            Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height)
        }
    }

    /// Turns ProRAW on or off, reconfiguring only when the state actually changes.
    private func setProRAW(_ enabled: Bool) {
        let wanted = enabled && photoOutput.isAppleProRAWSupported
        guard photoOutput.isAppleProRAWEnabled != wanted else { return }
        session.beginConfiguration()
        photoOutput.isAppleProRAWEnabled = wanted
        session.commitConfiguration()
    }

    /// Works out which formats this lens offers and keeps the current choice if it still can.
    private func refreshFormats() {
        setProRAW(false)

        var available: [CaptureFormat] = [.heif]
        // RAW records the whole sensor and ignores the crop, so the 8× crop is HEIF only.
        if currentZoom > 1 {
            formats = available
            format = .heif
            return
        }
        if photoOutput.availableRawPhotoPixelFormatTypes.contains(where: { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }) {
            available.append(.raw)
        }
        if photoOutput.isAppleProRAWSupported { available.append(.proRaw) }
        formats = available
        if !formats.contains(format) { format = .heif }

        if format == .proRaw { setProRAW(true) }
    }

    private func observeSession() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil
        ) { [weak self] note in
            let raw = note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int
            let reason = raw.flatMap { AVCaptureSession.InterruptionReason(rawValue: $0) }
            self?.eventSink.yield(.interrupted(CameraService.describe(reason)))
        })
        observers.append(center.addObserver(
            forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: nil
        ) { [weak self] _ in
            self?.eventSink.yield(.interruptionEnded)
        })
        observers.append(center.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil
        ) { [weak self] note in
            guard let self else { return }
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? AVError
            if error?.code == .mediaServicesWereReset {
                // Apple's guidance: restart the session after a media-services reset.
                queue.async { if !self.session.isRunning { self.session.startRunning() } }
            }
            eventSink.yield(.runtimeError(error?.localizedDescription ?? "The camera stopped unexpectedly."))
        })
    }

    private func observePressure(on device: AVCaptureDevice) {
        pressureObservation = device.observe(\.systemPressureState, options: [.new]) { [weak self] device, _ in
            let level = device.systemPressureState.level
            self?.eventSink.yield(.thermal(ThermalLevel(level)))
            switch level {
            case .serious, .critical:
                self?.eventSink.yield(.pressure("The phone is hot. The camera may slow down."))
            case .shutdown:
                self?.eventSink.yield(.pressure("The phone is too hot. The camera has stopped."))
                self?.eventSink.yield(.thermalShutdown)
            default:
                self?.eventSink.yield(.pressure(nil))
            }
        }
    }

    /// Runs `work` on the session queue with the active device locked for configuration.
    private func withDevice(_ work: @escaping @Sendable (AVCaptureDevice) throws -> Void) async throws {
        try await onQueue { [self] in
            guard let device = input?.device else { return }
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            try work(device)
        }
    }

    private func onQueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            queue.async {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func describe(_ reason: AVCaptureSession.InterruptionReason?) -> String {
        switch reason {
        case .videoDeviceNotAvailableInBackground: return "Lensora is in the background."
        case .videoDeviceInUseByAnotherClient: return "Another app is using the camera."
        case .audioDeviceInUseByAnotherClient: return "Another app is using the microphone."
        case .videoDeviceNotAvailableWithMultipleForegroundApps: return "The camera is unavailable while another app is on screen."
        case .videoDeviceNotAvailableDueToSystemPressure: return "The phone is too hot to use the camera."
        default: return "The camera was paused by iOS."
        }
    }

    private static func focalLength(_ device: AVCaptureDevice) -> Double? {
        let format = device.activeFormat
        let largest = format.supportedMaxPhotoDimensions.max {
            Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height)
        }
        return CapabilityProbe.equivalentFocalLength(
            horizontalFieldOfView: Double(format.videoFieldOfView),
            width: Double(largest?.width ?? 4),
            height: Double(largest?.height ?? 3))
    }

    private func order(_ kind: String) -> Int {
        switch kind {
        case "ultraWide": return 0
        case "wide": return 1
        case "front": return 3
        default: return 2
        }
    }
}

/// Collects one photo and reports it once capture has fully finished.
/// Resumes a continuation exactly once, whichever of capture or timeout happens first.
final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private var continuation: CheckedContinuation<T, Error>?
    private let lock = NSLock()

    init(_ continuation: CheckedContinuation<T, Error>) {
        self.continuation = continuation
    }

    /// Returns true if this call resumed it.
    @discardableResult
    func resume(with result: Result<T, Error>) -> Bool {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        guard let pending else { return false }
        pending.resume(with: result)
        return true
    }
}

/// With RAW formats iOS delivers two photos (the DNG and the HEIF) before capture finishes.
final class PhotoCaptureDelegate: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private let completion: @Sendable (Result<CapturedPhoto, Error>) -> Void
    private var result = CapturedPhoto()
    private var processingError: Error?

    init(completion: @escaping @Sendable (Result<CapturedPhoto, Error>) -> Void) {
        self.completion = completion
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error {
            AppLog.error("Photo processing failed (\(photo.isRawPhoto ? "RAW" : "processed")): \(String(describing: error))", .photo)
        } else {
            AppLog.debug("Photo delivered: \(photo.isRawPhoto ? "RAW" : "processed")", .photo)
        }
        if let error {
            processingError = error
        } else if photo.isRawPhoto {
            result.raw = photo.fileDataRepresentation()
        } else {
            result.processed = photo.fileDataRepresentation()
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        if let failure = error ?? processingError {
            AppLog.error("Photo capture failed: \(String(describing: failure))", .photo)
        }
        if let error = error ?? processingError {
            completion(.failure(error))
        } else if result.processed != nil || result.raw != nil {
            completion(.success(result))
        } else {
            completion(.failure(CameraError.noPhotoData))
        }
    }
}
