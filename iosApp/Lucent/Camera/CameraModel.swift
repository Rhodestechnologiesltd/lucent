import AVFoundation
import CoreGraphics
import Observation
import Shared
import SwiftUI
import UIKit

/// Runs async work so that only the latest request matters: while one call is in flight, newer
/// requests replace each other and only the last one runs next. Used for sliders, which send
/// many values per second.
@MainActor
final class LatestOnly {
    private var pending: (@MainActor () async -> Void)?
    private var running = false

    func submit(_ work: @escaping @MainActor () async -> Void) {
        pending = work
        guard !running else { return }
        running = true
        Task { @MainActor in
            while let next = self.pending {
                self.pending = nil
                await next()
            }
            self.running = false
        }
    }

    func cancelPending() { pending = nil }
}

/// A standard stop with its photographer-facing label.
struct Stop: Equatable {
    let value: Double
    let label: String
}

/// The state the viewfinder shows. Lives on the main actor; all camera work happens inside
/// `CameraService` on its own queue. Exposure decisions are made by the shared Kotlin
/// `ExposureRules`, so they behave identically on Android.
@MainActor
@Observable
final class CameraModel {

    enum Status: Equatable {
        case starting
        case denied
        case running
        case paused(String)
        case failed(String)
    }

    enum FocusMode: Equatable {
        case auto
        case manual
    }

    /// The control the adjustment bar is showing.
    enum Control: Hashable, CaseIterable {
        case focus, iso, shutter, ev, wb
    }

    enum Peaking: Int, CaseIterable {
        case off, low, medium, high

        var label: String {
            switch self {
            case .off: return "PEAK"
            case .low: return "PK L"
            case .medium: return "PK M"
            case .high: return "PK H"
            }
        }

        var level: PeakingLevel? {
            switch self {
            case .off: return nil
            case .low: return .low
            case .medium: return .medium
            case .high: return .high
            }
        }

        var next: Peaking { Peaking(rawValue: (rawValue + 1) % Peaking.allCases.count) ?? .off }
    }

    // Camera
    private(set) var status: Status = .starting
    private(set) var lenses: [LensOption] = []
    private(set) var selectedLens: LensOption?
    private(set) var isCapturing = false
    private(set) var isSwitchingLens = false
    private(set) var savedCount = 0
    private(set) var message: String? {
        // Every message the person sees (including every error) is also in the log.
        didSet { if let message, message != oldValue { AppLog.info("On screen: \(message)", .ui) } }
    }
    private(set) var pressureNote: String?
    var activeControl: Control = .focus

    // Focus
    private(set) var focusMode: FocusMode = .auto
    /// 0 = closest focus, 1 = farthest. In autofocus this follows the lens as it moves.
    private(set) var lensPosition: Float = 0.5
    private(set) var isAdjustingFocus = false
    /// Where the user last tapped, in viewfinder coordinates; drawn as a focus square.
    private(set) var tapPoint: CGPoint?
    private(set) var tapID = 0
    var peaking: Peaking = .medium {
        didSet { updatePeaking() }
    }
    private(set) var peakingImage: CGImage?

    // Exposure and colour (state owned by the shared rules)
    private(set) var exposure: ExposureControls?
    /// EV difference between the current exposure and what the meter wants.
    private(set) var meterOffset: Double = 0
    /// The latest exposure the camera reported (for scene suggestions).
    private(set) var lastReading: ExposureReading?
    /// Previews of what was shot, by session.
    let sessions = SessionLibrary()
    private(set) var isoStops: [Double] = []
    /// Shortest first, so the slider gets brighter to the right like the others.
    private(set) var shutterStops: [Stop] = []
    private(set) var evRange: ClosedRange<Double> = -3...3
    private(set) var histogram: HistogramFrame?
    /// Changes whenever a stepped control lands on a new stop; drives a selection haptic.
    private(set) var stepTick = 0

    /// Horizon guide over the viewfinder; on by default and remembered.
    let level = LevelMonitor()
    var showLevel: Bool = UserDefaults.standard.object(forKey: "lucent.level.v1") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(showLevel, forKey: "lucent.level.v1")
            if showLevel { level.start() } else { level.stop() }
        }
    }

    // Video
    private(set) var mode: CaptureMode = .photo
    /// What the person asked for; the lens may apply something close (see `videoSetup.notes`).
    private(set) var videoSettings: VideoSettings = CameraModel.loadVideoSettings()
    private(set) var videoSetup: VideoSetup?
    private(set) var recordingPhase: RecordingPhase = .idle
    private(set) var recordingStartedAt: Date?
    /// Microphone level in dBFS while in video mode; nil when recording without sound.
    private(set) var audioLevel: Double?
    private(set) var hasMicrophone = false
    /// Sound left out of the recording. Can be switched at any time, also while recording.
    private(set) var micMuted = false

    // MARK: Lucent Pro

    /// Read live from the App Store entitlements.
    var isPro: Bool { SubscriptionManager.shared.isPro }
    /// Set when a free user reaches for a Pro feature; the screen shows the paywall and clears it.
    var paywallRequest: PaywallView.Reason?

    /// True for Pro; otherwise asks for the paywall and leaves the feature alone.
    private func requirePro(_ reason: PaywallView.Reason) -> Bool {
        if isPro { return true }
        paywallRequest = reason
        return false
    }

    /// Video settings a free user records with: ProRes becomes HEVC, Apple Log becomes HDR (HLG).
    static func freeTier(_ settings: VideoSettings) -> VideoSettings {
        var free = settings
        if free.codec == .prores { free.codec = .hevc }
        if free.range == .log { free.range = .hlg }
        return free
    }

    /// When Pro ends (or at launch without it): back to what the free version offers.
    /// Saved preferences are kept, so they return if Pro is bought again.
    func enforceFreeTier() async {
        guard !isPro, status == .running else { return }
        if mode == .photo, format != .heif {
            format = await service.setFormat(.heif)
        }
        for control in Control.allCases where chip(control).badge == "M" {
            setAuto(control)
        }
        if mode == .video, !isRecordingBusy, let lens = selectedLens,
           Self.freeTier(videoSettings) != videoSettings {
            await reconfigure(lens: lens, mode: .video, video: videoSettings, audio: hasMicrophone)
        }
    }
    private(set) var minutesLeft: Int?
    /// The last recording, kept so it can be played back here (a copy is in Photos).
    private(set) var lastClip: URL?
    @ObservationIgnored private var recordingAttempt = 0
    private(set) var activeVideoPresetID: String? = UserDefaults.standard.string(forKey: "lucent.videopreset.v1")
    var showShutterAngle: Bool = UserDefaults.standard.object(forKey: "lucent.angle.v1") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showShutterAngle, forKey: "lucent.angle.v1") }
    }

    // Monitoring
    var falseColor: Bool = UserDefaults.standard.bool(forKey: "lucent.falsecolor.v1") {
        didSet {
            UserDefaults.standard.set(falseColor, forKey: "lucent.falsecolor.v1")
            service.analyzer.setFalseColor(falseColor)
            if !falseColor { falseColorImage = nil }
        }
    }
    private(set) var falseColorImage: CGImage?

    var isRecordingBusy: Bool { RecordingMachine.shared.isBusy(phase: recordingPhase) }

    /// False while ProRes is selected: iOS cannot run peaking, histogram, false colour and look
    /// preview alongside a ProRes recording, so they are off and the viewfinder says why.
    var monitoringAvailable: Bool { mode != .video || (videoSetup?.monitoring ?? true) }

    /// How much live analysis the phone's temperature allows.
    private(set) var analysisLoad: AnalysisLoad = .normal

    /// True while the Camera Control button's overlay is open; the on-screen dial steps aside.
    private(set) var cameraControlsOpen = false
    @ObservationIgnored private var cameraControls: CameraControls?

    // Formats and looks
    private(set) var format: CaptureFormat = .heif
    private(set) var formats: [CaptureFormat] = [.heif]
    let looks = LookLibrary()
    private(set) var activeLook: LookCube?
    private(set) var lookImage: CGImage?

    // Scene profiles (rules in the shared SceneEngine)
    let scenes = SceneStore()
    let motion = MotionMonitor()
    private(set) var activeProfile: SceneProfile?
    /// Controls the user changed by hand while a profile is active.
    private(set) var overridden: Set<Control> = []
    /// The profile's preferred shutter while emulated shutter priority runs.
    @ObservationIgnored private var priorityHeld: Double?
    /// The shutter the scene wants on this lens; `priorityHeld` may be slower in dim light.
    @ObservationIgnored private var priorityPreferred: Double?
    @ObservationIgnored private var priorityShutter: Double?
    @ObservationIgnored private var priorityIso: Double?
    /// Set when shutter priority is at an end stop and cannot reach the metered exposure.
    private(set) var priorityLimit: PriorityLimit = .withinRange

    let service = CameraService()
    @ObservationIgnored private var caps: DeviceCapabilities?
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private let focusRequests = LatestOnly()
    @ObservationIgnored private let exposureRequests = LatestOnly()
    @ObservationIgnored private let biasRequests = LatestOnly()
    @ObservationIgnored private let whiteBalanceRequests = LatestOnly()

    // MARK: - Derived display

    /// The 4× lens cannot focus closer than about 1.16 m. When autofocus settles at its closest
    /// position, the subject is probably nearer than that. A hint, not a measurement.
    var telephotoMayBeTooClose: Bool {
        selectedLens?.kind == "telephoto" && focusMode == .auto && !isAdjustingFocus && lensPosition <= 0.02
    }

    var focusLabel: String {
        switch focusMode {
        case .auto: return isAdjustingFocus ? "AF …" : "AF"
        case .manual: return "MF \(Int((lensPosition * 100).rounded()))"
        }
    }

    var isExposureManual: Bool { exposure?.iso.mode == .manual }

    var exposureLabel: String {
        guard let exposure else { return "AE" }
        if exposure.iso.mode == .manual { return "M \(ExposureMath.shared.formatEv(ev: meterOffset))" }
        return "AE"
    }

    struct Chip {
        let title: String
        let value: String
        /// "A" auto, "M" manual, "–" not available on this lens.
        let badge: String
        let available: Bool
    }

    func chip(_ control: Control) -> Chip {
        switch control {
        case .focus:
            return Chip(title: "FOCUS", value: focusMode == .auto ? "AF" : "\(Int((lensPosition * 100).rounded()))",
                        badge: focusMode == .auto ? "A" : "M", available: true)
        case .iso:
            let value = applied(exposure?.iso).map { "\(Int($0.rounded()))" } ?? "—"
            return Chip(title: "ISO", value: value, badge: profileBadge(.iso, fallback: badge(exposure?.iso)),
                        available: isAvailable(exposure?.iso))
        case .shutter:
            let value = applied(exposure?.shutterSeconds).map { shutterText($0) } ?? "—"
            return Chip(title: "SHUTTER", value: value,
                        badge: profileBadge(.shutter, fallback: badge(exposure?.shutterSeconds)),
                        available: isAvailable(exposure?.shutterSeconds))
        case .ev:
            if let exposure, !exposure.exposureBiasActive {
                return Chip(title: "METER", value: ExposureMath.shared.formatEv(ev: meterOffset), badge: "M", available: true)
            }
            let bias = exposure?.exposureBiasEv.requested?.doubleValue ?? 0
            return Chip(title: "EV", value: ExposureMath.shared.formatEv(ev: bias),
                        badge: profileBadge(.ev, fallback: badge(exposure?.exposureBiasEv)),
                        available: isAvailable(exposure?.exposureBiasEv))
        case .wb:
            let value = applied(exposure?.whiteBalanceKelvin).map { "\(Int(($0 / 50).rounded()) * 50)K" } ?? "—"
            return Chip(title: "WB", value: value, badge: profileBadge(.wb, fallback: badge(exposure?.whiteBalanceKelvin)),
                        available: isAvailable(exposure?.whiteBalanceKelvin))
        }
    }

    /// Whether the active control is automatic (the AUTO button is lit).
    func isAuto(_ control: Control) -> Bool {
        switch control {
        case .focus: return focusMode == .auto
        case .iso, .shutter: return exposure?.iso.mode != .manual
        case .ev: return exposure?.exposureBiasEv.mode != .manual
        case .wb: return exposure?.whiteBalanceKelvin.mode != .manual
        }
    }

    // Slider positions
    var isoIndex: Int { nearestIndex(in: isoStops, to: shown(exposure?.iso)) }
    var shutterIndex: Int { nearestIndex(in: shutterStops.map(\.value), to: shown(exposure?.shutterSeconds)) }
    var evValue: Double { exposure?.exposureBiasEv.requested?.doubleValue ?? 0 }
    var kelvinValue: Double { shown(exposure?.whiteBalanceKelvin) ?? 5500 }

    // MARK: - Lifecycle

    func start() async {
        status = .starting
        guard await CameraService.requestAccess() else {
            AppLog.warning("Camera access denied", .camera)
            status = .denied
            return
        }
        listenForEvents()
        Self.removeStaleClips()
        if lenses.isEmpty { lenses = service.availableLenses() }
        guard let lens = selectedLens ?? lenses.first(where: { $0.kind == "wide" }) ?? lenses.first else {
            status = .failed(CameraError.noCamera.localizedDescription)
            return
        }
        do {
            let setup = try await service.start(lensID: lens.id)
            lensReady(lens, setup: setup)
            status = .running
            AppLog.info("Camera started: \(lens.name) lens, lenses available: \(lenses.map(\.name).joined(separator: ", "))", .camera)
            if showLevel { level.start() }
            service.analyzer.setFalseColor(falseColor)
            await restoreFormat()
            await installCameraControls()
        } catch {
            AppLog.error("Camera failed to start: \(error.localizedDescription)", .camera)
            status = .failed(error.localizedDescription)
        }
        updatePeaking()
        await applySelectedLook()
        motion.onChange = { [weak self] _ in self?.startShutterPriority() }
        if UserDefaults.standard.string(forKey: Self.modeKey) == CaptureMode.video.rawValue {
            await setMode(.video)
        } else {
            await applyProfile(scenes.activeID)
        }
        await recoverUnfinishedRecordings()
    }

    /// Used while the capabilities sheet inspects the cameras.
    func pause() async {
        guard !isRecordingBusy else { return }
        await service.stop()
    }
    func resume() async { await service.resume() }

    // MARK: - Lenses

    func select(_ lens: LensOption) async {
        guard lens != selectedLens, !isSwitchingLens, status == .running else { return }
        if isRecordingBusy {
            // While recording, the back lenses change by zooming the one video camera, so the file
            // continues. The front camera cannot be reached without ending the recording.
            guard mode == .video, lens.kind != "front", selectedLens?.kind != "front" else { return }
            do {
                _ = try await service.selectLens(id: lens.id)
                selectedLens = lens
                AppLog.info("Lens changed while recording: \(lens.name)", .video)
            } catch {
                AppLog.warning("Lens change while recording failed: \(error.localizedDescription)", .video)
            }
            return
        }
        isSwitchingLens = true
        defer { isSwitchingLens = false }
        focusRequests.cancelPending()
        exposureRequests.cancelPending()
        biasRequests.cancelPending()
        whiteBalanceRequests.cancelPending()
        do {
            let setup = try await service.selectLens(id: lens.id)
            AppLog.info("Lens selected: \(lens.name)", .camera)
            lensReady(lens, setup: setup)
            if mode == .photo { await restoreFormat() }
            await installCameraControls()
            // A new lens starts automatic, so the active profile or preset is applied to it afresh.
            await reapplyProfile()
        } catch {
            message = error.localizedDescription
        }
    }

    /// Each lens starts fully automatic with its own ranges and formats.
    private func lensReady(_ lens: LensOption, setup: LensSetup) {
        let ranges = setup.ranges
        formats = setup.formats
        format = setup.format
        videoSetup = setup.video
        if setup.video?.monitoring == false {
            peakingImage = nil
            histogram = nil
            falseColorImage = nil
            lookImage = nil
        }
        if let notes = setup.video?.notes, !notes.isEmpty {
            message = notes.map(\.sentence).joined(separator: " ")
        }
        selectedLens = lens
        let caps = SharedBridge.capabilities(for: lens, ranges: ranges)
        self.caps = caps
        exposure = ExposureRules.shared.initial(caps: caps)
        meterOffset = 0
        isoStops = ranges.iso.map { range in
            ExposureMath.shared.isoStopsWithin(range: ValueRange(min: range.lowerBound, max: range.upperBound))
                .map { $0.doubleValue }
        } ?? []
        shutterStops = ranges.shutterSeconds.map { range in
            ExposureMath.shared.shutterStopsWithin(range: ValueRange(min: range.lowerBound, max: range.upperBound))
                .reversed()
                .map { Stop(value: $0.seconds, label: $0.label) }
        } ?? []
        evRange = max(-3, ranges.exposureBias.lowerBound)...min(3, ranges.exposureBias.upperBound)
        enterAutoFocusState()
    }

    // MARK: - Focus

    /// Called continuously while the slider moves; only the latest position is sent.
    func setManualFocus(_ value: Float) {
        guard status == .running, requirePro(.manualControls) else { return }
        focusMode = .manual
        lensPosition = min(max(value, 0), 1)
        tapPoint = nil
        updatePeaking()
        let position = lensPosition
        focusRequests.submit { [service] in await service.setManualFocus(lensPosition: position) }
    }

    func returnToAutoFocus() {
        guard status == .running else { return }
        enterAutoFocusState()
        focusRequests.submit { [service] in await service.setContinuousAutoFocus() }
    }

    func focus(atDevicePoint devicePoint: CGPoint, viewPoint: CGPoint) {
        guard status == .running else { return }
        focusMode = .auto
        tapPoint = viewPoint
        tapID += 1
        updatePeaking()
        focusRequests.submit { [service] in await service.focus(at: devicePoint) }
    }

    func clearTapMarker(id: Int) {
        if id == tapID { tapPoint = nil }
    }

    // MARK: - Exposure

    func setIso(index: Int) {
        guard requirePro(.manualControls) else { return }
        AppLog.debug("ISO set to \(isoStops.indices.contains(index) ? Int(isoStops[index]) : -1)", .camera)
        // An index outside the stops (a stale dial after a lens change) must change nothing.
        guard let caps, let state = exposure, isoStops.indices.contains(index) else { return }
        userOverride([.iso, .shutter])
        applyExposure(ExposureRules.shared.setIso(state: state, caps: caps, iso: isoStops[index]))
    }

    func setShutter(index: Int) {
        guard requirePro(.manualControls) else { return }
        AppLog.debug("Shutter set to \(shutterStops.indices.contains(index) ? shutterStops[index].label : "?")", .camera)
        guard let caps, let state = exposure, shutterStops.indices.contains(index) else { return }
        userOverride([.iso, .shutter])
        applyExposure(ExposureRules.shared.setShutter(state: state, caps: caps, seconds: shutterStops[index].value))
    }

    /// ISO and shutter go back to automatic together. Compensation, if set, applies again.
    func exposureToAuto() {
        userOverride([.iso, .shutter])
        guard let state = exposure else { return }
        let next = ExposureRules.shared.exposureToAuto(state: state)
        exposure = next
        let bias = next.exposureBiasEv.requested?.doubleValue ?? 0
        exposureRequests.submit { [service] in
            await service.setAutoExposure()
            await service.setExposureBias(ev: bias)
        }
    }

    func setExposureBias(_ ev: Double) {
        AppLog.debug("EV set to \(ev)", .camera)
        userOverride([.ev])
        guard let caps, let state = exposure else { return }
        let stepped = (ev * 3).rounded() / 3
        let outcome = ExposureRules.shared.setExposureBias(state: state, caps: caps, ev: stepped)
        guard outcome.rejection == nil else { return refuse() }
        noteStep(from: state.exposureBiasEv.requested?.doubleValue, to: outcome.controls.exposureBiasEv.requested?.doubleValue)
        exposure = outcome.controls
        let value = outcome.controls.exposureBiasEv.requested?.doubleValue ?? 0
        biasRequests.submit { [service] in await service.setExposureBias(ev: value) }
    }

    func exposureBiasToZero() {
        userOverride([.ev])
        guard let state = exposure else { return }
        exposure = ExposureRules.shared.resetExposureBias(state: state)
        biasRequests.submit { [service] in await service.setExposureBias(ev: 0) }
    }

    func setWhiteBalance(_ kelvin: Double) {
        guard requirePro(.manualControls) else { return }
        AppLog.debug("White balance set to \(Int(kelvin)) K", .camera)
        userOverride([.wb])
        guard let caps, let state = exposure else { return }
        let stepped = (kelvin / 100).rounded() * 100
        let outcome = ExposureRules.shared.setWhiteBalance(state: state, caps: caps, kelvin: stepped)
        guard outcome.rejection == nil else { return refuse() }
        noteStep(from: state.whiteBalanceKelvin.requested?.doubleValue, to: outcome.controls.whiteBalanceKelvin.requested?.doubleValue)
        exposure = outcome.controls
        let value = outcome.controls.whiteBalanceKelvin.requested?.doubleValue ?? stepped
        whiteBalanceRequests.submit { [service] in await service.setWhiteBalance(kelvin: value) }
    }

    func whiteBalanceToAuto() {
        userOverride([.wb])
        guard let state = exposure else { return }
        exposure = ExposureRules.shared.whiteBalanceToAuto(state: state)
        whiteBalanceRequests.submit { [service] in await service.setAutoWhiteBalance() }
    }

    /// The AUTO / AF button in the adjustment bar.
    func setAuto(_ control: Control) {
        AppLog.debug("\(control) set to automatic", .camera)
        switch control {
        case .focus: returnToAutoFocus()
        case .iso, .shutter: exposureToAuto()
        case .ev: exposureBiasToZero()
        case .wb: whiteBalanceToAuto()
        }
    }

    // MARK: - Formats

    /// HEIF → RAW → ProRAW → HEIF, skipping formats this lens cannot capture.
    func cycleFormat() async {
        guard mode == .photo, status == .running, let index = formats.firstIndex(of: format) else { return }
        let next = formats[(index + 1) % formats.count]
        if next != .heif, !requirePro(.rawFormats) { return }
        format = await service.setFormat(next)
        UserDefaults.standard.set(format.rawValue, forKey: Self.formatKey)
    }

    private static let formatKey = "lucent.format.v1"

    /// Lucent remembers the last format you chose, across launches and lens changes. A lens
    /// that cannot capture it uses HEIF until you return to one that can.
    private func restoreFormat() async {
        guard let saved = UserDefaults.standard.string(forKey: Self.formatKey),
              let preferred = CaptureFormat(rawValue: saved),
              preferred != format, formats.contains(preferred),
              preferred == .heif || isPro else { return }
        format = await service.setFormat(preferred)
    }

    // MARK: - Video

    private static let modeKey = "lucent.mode.v1"
    private static let videoKey = "lucent.video.v1"

    private static func loadVideoSettings() -> VideoSettings {
        guard let data = UserDefaults.standard.data(forKey: videoKey),
              let saved = try? JSONDecoder().decode(VideoSettings.self, from: data) else { return VideoSettings() }
        return saved
    }

    /// Photo ↔ video. The microphone is asked for the first time video opens; without it,
    /// videos are recorded silently and the viewfinder says so.
    func setMode(_ newMode: CaptureMode) async {
        // Not while a photo is still being captured: the photo output would be removed under it.
        guard newMode != mode, status == .running, !isRecordingBusy, !isSwitchingLens, !isCapturing,
              let lens = selectedLens else { return }
        let audio = newMode == .video ? await CameraService.requestMicrophoneAccess() : false
        await reconfigure(lens: lens, mode: newMode, video: videoSettings, audio: audio)
    }

    /// From the video settings sheet. Every change the lens could not make is reported.
    func applyVideoSettings(_ settings: VideoSettings) async {
        var settings = settings
        if !isPro {
            if settings.codec == .prores { paywallRequest = .prores }
            else if settings.range == .log { paywallRequest = .log }
            settings = Self.freeTier(settings)
        }
        videoSettings = settings
        if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: Self.videoKey) }
        guard mode == .video, let lens = selectedLens, !isRecordingBusy else { return }
        await reconfigure(lens: lens, mode: .video, video: settings, audio: hasMicrophone)
    }

    private func reconfigure(lens: LensOption, mode newMode: CaptureMode, video requested: VideoSettings, audio: Bool) async {
        // ProRes and Apple Log are Pro; the free version records the nearest free settings.
        let video = isPro ? requested : Self.freeTier(requested)
        isSwitchingLens = true
        defer { isSwitchingLens = false }
        focusRequests.cancelPending()
        exposureRequests.cancelPending()
        biasRequests.cancelPending()
        whiteBalanceRequests.cancelPending()
        message = nil
        do {
            let setup = try await service.setMode(newMode, video: video, audio: audio)
            AppLog.info("Mode: \(newMode.rawValue)\(newMode == .video ? ", requested \(video.summary) \(video.codec.label), microphone \(audio ? "on" : "off")" : "")", .camera)
            mode = newMode
            UserDefaults.standard.set(newMode.rawValue, forKey: Self.modeKey)
            hasMicrophone = newMode == .video && audio
            audioLevel = nil
            lensReady(lens, setup: setup)
            if newMode == .photo { await restoreFormat() }
            if newMode == .video {
                updateStorageEstimate()
                if !audio { message = joined(message, "Microphone access is off, so videos are silent. Allow it in Settings > Privacy & Security > Microphone.") }
            }
            await installCameraControls()
            await reapplyProfile()
        } catch {
            AppLog.error("mode change failed: \(error.localizedDescription)", .video)
            message = error.localizedDescription
        }
    }

    /// Photo mode uses scene profiles; video mode uses video presets.
    private func reapplyProfile() async {
        if mode == .video {
            await apply(videoSceneProfile())
        } else {
            await applyProfile(scenes.activeID)
        }
    }

    static func shortVideoName(_ preset: VideoPreset) -> String {
        switch preset.presetId {
        case "video.snowbeach": return "Snow"
        case "video.sun": return "Sun"
        case "video.lowlight": return "Night"
        default: return preset.name
        }
    }

    var activeVideoPreset: VideoPreset? {
        VideoPresets.shared.all.first { $0.presetId == activeVideoPresetID }
    }

    /// Applies a video preset (nil = none) as far as the lens supports it: frame rate and
    /// stabilisation first, then its shutter angle with ISO following the light.
    func chooseVideoPreset(_ id: String?) async {
        activeVideoPresetID = id
        UserDefaults.standard.set(id, forKey: "lucent.videopreset.v1")
        guard mode == .video else { return }
        if let preset = activeVideoPreset, let options = videoSetup?.options {
            let current = (videoSetup?.applied ?? videoSettings).choice
            let result = VideoPresets.shared.choiceFor(preset: preset, current: current, caps: options.capabilities)
            let next = VideoSettings(result.applied)
            if next == videoSetup?.applied {
                // Exposure-only scene: no need to reconfigure the camera.
                await reapplyProfile()
            } else {
                await applyVideoSettings(next)
            }
        } else {
            await reapplyProfile()
        }
    }

    /// A video scene as a profile, so it runs through the same engine as photo scenes: its
    /// compensation and face metering, and its shutter angle held while ISO follows the light
    /// (the badge warns at the limits). Nil when no scene is chosen.
    private func videoSceneProfile() -> SceneProfile? {
        guard mode == .video, let preset = activeVideoPreset else { return nil }
        var shutter: KotlinDouble?
        if let angle = preset.shutterAngle?.doubleValue, let fps = videoSetup?.applied.fps {
            shutter = KotlinDouble(value: VideoRules.shared.shutterForAngle(angle: angle, fps: Int32(fps)))
        }
        return SceneProfile(
            profileId: preset.presetId, name: preset.name, kind: .custom, builtIn: true,
            exposureBiasEv: preset.exposureBiasEv, shutterPrioritySeconds: shutter,
            steadyShutterSeconds: nil, maxIso: preset.maxIso, whiteBalanceKelvin: nil,
            faceDrivenExposure: preset.faceDrivenExposure, guidance: preset.guidance)
    }

    /// Shutter as angle (video, when chosen) or as time.
    func shutterText(_ seconds: Double) -> String {
        if mode == .video, showShutterAngle, let fps = videoSetup?.applied.fps {
            return VideoRules.shared.formatAngle(angle: VideoRules.shared.shutterAngle(shutterSeconds: seconds, fps: Int32(fps)))
        }
        return ExposureMath.shared.formatShutter(seconds: seconds)
    }

    /// Sets a manual shutter at an exact angle, e.g. 180° = 1/48 s at 24 fps. ISO stays as it was.
    func setShutterAngle(_ angle: Double) {
        guard mode == .video, let fps = videoSetup?.applied.fps, requirePro(.manualControls) else { return }
        userOverride([.iso, .shutter])
        guard let caps, let state = exposure else { return }
        let seconds = VideoRules.shared.shutterForAngle(angle: angle, fps: Int32(fps))
        applyExposure(ExposureRules.shared.setShutter(state: state, caps: caps, seconds: seconds))
    }

    func toggleRecording() async {
        switch recordingPhase {
        case .idle: await startRecording()
        case .starting, .recording: await stopRecording()
        default: break
        }
    }

    private func startRecording() async {
        guard mode == .video, status == .running, !isSwitchingLens else { return }
        updateStorageEstimate()
        if let minutesLeft, minutesLeft < 1 {
            message = "Not enough free space to record. Free some space in Settings > General > iPhone Storage."
            return
        }
        advance(.startRequested)
        recordingAttempt += 1
        let attempt = recordingAttempt
        message = nil
        // Never record silence by surprise: say so before the recording starts.
        if !hasMicrophone {
            message = "Recording without sound: allow the microphone in Settings › Lensora."
        } else if micMuted {
            message = "Microphone is off for this recording. Tap the mic to record sound."
        }
        // A new recording starts with the microphone as last set (the connection is rebuilt
        // when the mode or lens changes, so it is applied again here).
        await service.setMicrophoneMuted(micMuted)
        await service.startRecording()
        // If iOS never confirms the start, release the controls rather than leave them locked.
        // Checked against this attempt only, so a quick stop-and-restart is not marked as failed.
        try? await Task.sleep(for: .seconds(5))
        if attempt == recordingAttempt, recordingPhase == .starting {
            AppLog.error("recording did not start within 5 s", .video)
            advance(.failed)
            message = "Recording did not start. Try again."
        }
    }

    func setMicMuted(_ muted: Bool) async {
        guard hasMicrophone else { return }
        micMuted = muted
        await service.setMicrophoneMuted(muted)
        AppLog.info("Microphone \(muted ? "muted" : "on")\(recordingPhase == .recording ? " during recording" : "")", .video)
    }

    /// Free version: a copy of the video with the mark replaces the recording. If marking fails
    /// the recording is kept as it is rather than lost.
    /// nil: marking was interrupted in the background; the recording stays for the next launch.
    private func markedIfFree(_ file: URL) async -> URL? {
        guard !isPro else { return file }
        // Already marked (a rescued clip whose save failed): never mark twice.
        if file.lastPathComponent.contains("-marked-") { return file }
        message = "Adding the Lensora watermark…"
        do {
            let marked = try await Watermark.stamp(videoAt: file)
            try? FileManager.default.removeItem(at: file)
            message = nil
            return marked
        } catch {
            message = nil
            if UIApplication.shared.applicationState != .active {
                AppLog.warning("Watermark interrupted in the background; recording kept for next launch", .video)
                return nil
            }
            // A real failure with Lucent open: keep the video rather than lose it.
            AppLog.error("Watermark could not be added to a video: \(error.localizedDescription)", .video)
            return file
        }
    }

    // MARK: Storage safety

    static func freeBytes() -> Int64? {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        return (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
    }

    /// Whether Photos can copy a file of this size and still leave a safety margin (500 MB).
    /// Unknown free space counts as room: an estimate must never block saving.
    nonisolated static func copyFits(freeBytes: Int64?, fileBytes: Int64) -> Bool {
        guard let freeBytes else { return true }
        return freeBytes > fileBytes + 500_000_000
    }

    /// Puts a clip back in the recovery folder (recovered and saved at the next launch).
    static func rescue(_ file: URL) {
        guard file.deletingLastPathComponent().standardizedFileURL != RecordingFolder.url.standardizedFileURL else { return }
        let marked = file.lastPathComponent.contains("-marked-")
        let target = RecordingFolder.url.appendingPathComponent(
            "Recording-\(marked ? "marked-" : "")rescued-\(UUID().uuidString).mov")
        do {
            try FileManager.default.moveItem(at: file, to: target)
            AppLog.info("Clip moved to the recovery folder", .video)
        } catch {
            AppLog.error("Clip could not be moved to the recovery folder: \(error.localizedDescription)", .video)
        }
    }

    private func stopRecording() async {
        advance(.stopRequested)
        await service.stopRecording()
    }

    private func advance(_ event: RecordingEvent) {
        let next = RecordingMachine.shared.next(phase: recordingPhase, event: event)
        guard next != recordingPhase else { return }
        recordingPhase = next
        if next == .recording { recordingStartedAt = Date() }
        if next == .idle { recordingStartedAt = nil }
        // Keep the screen awake while a recording is running or being saved.
        UIApplication.shared.isIdleTimerDisabled = RecordingMachine.shared.isBusy(phase: next)
    }

    private func recordingFinished(_ file: URL?, problem: String?) async {
        // Mute lasts for one recording only, so a later video never comes out silent by surprise.
        if micMuted { await setMicMuted(false) }
        guard let recorded = file else {
            advance(.finishedEmpty)
            message = "Recording failed: \(problem ?? "unknown reason")."
            return
        }
        let seconds = recordingStartedAt.map { Date().timeIntervalSince($0) } ?? 0
        advance(.finishedWithFile)
        // A recording often ends because the app went to the background; ask iOS for time to
        // finish saving it.
        let background = UIApplication.shared.beginBackgroundTask(withName: "Save video")
        defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }
        guard let file = await markedIfFree(recorded) else {
            // The watermark was interrupted (Lucent went to the background). The recording stays
            // in the recovery folder and is finished, never saved unmarked, at the next launch.
            advance(.saved)
            message = "Video kept. Lensora finishes saving it the next time you open it."
            return
        }
        // Photos copies the clip when Lucent keeps one for playback; with little space left that
        // copy would fail, so the file is handed over (moved) instead.
        let fileBytes = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        let roomForCopy = Self.copyFits(freeBytes: Self.freeBytes(), fileBytes: fileBytes)
        if !roomForCopy { AppLog.warning("Low storage: video handed to Photos without a playback copy", .video) }
        let kept = roomForCopy ? keepForPlayback(file) : file
        // If the copy for playback failed, Photos takes the file itself, so it is not left
        // in the recording folder to be "recovered" again at the next launch.
        let shotID = kept != file ? await sessions.beginVideo(kept) : nil
        do {
            let assetID = try await PhotoLibrary.saveVideo(kept, keepFile: kept != file)
            if let shotID { sessions.setAsset(assetID, for: shotID) }
            advance(.saved)
            message = "Video saved to Photos · \(Self.duration(seconds))"
        } catch {
            AppLog.error("saving video failed: \(error.localizedDescription)", .video)
            // Never leave the only copy in the cache (it is cleared at launch): back to the
            // recovery folder, so the next launch tries again.
            if let shotID { sessions.discard(shotID) }
            if kept == lastClip { lastClip = nil }
            Self.rescue(kept)
            advance(.failed)
            message = "The video could not be saved to Photos yet (\(error.localizedDescription)). It is kept and Lensora tries again next time it opens."
        }
        updateStorageEstimate()
    }

    /// Moves the finished file into Lucent's cache as "the last clip", replacing the previous one.
    private func keepForPlayback(_ file: URL) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        // "-marked-" travels with the name, so a rescued copy is never marked twice.
        let tag = file.lastPathComponent.contains("-marked-") ? "marked-" : ""
        let destination = caches.appendingPathComponent("LastClip-\(tag)\(UUID().uuidString).mov")
        do {
            try FileManager.default.moveItem(at: file, to: destination)
            // With full Photos access the session viewer plays earlier clips from Photos, so only the
            // latest copy is kept here; otherwise copies stay until the next launch.
            if let previous = lastClip, PhotoLibrary.hasFullAccess {
                try? FileManager.default.removeItem(at: previous)
                sessions.forgetClip(previous)
            }
            lastClip = destination
            return destination
        } catch {
            return file
        }
    }

    private func updateStorageEstimate() {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        guard let free = (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage else {
            // Unknown is not zero: never block recording because the estimate failed.
            minutesLeft = nil
            return
        }
        let settings = videoSetup?.applied ?? videoSettings
        minutesLeft = Int(VideoRules.shared.minutesLeft(freeBytes: free, megabytesPerMinute: settings.estimatedMBPerMinute))
    }

    /// Recordings cut off by a crash or forced quit are saved to Photos up to their last
    /// written fragment (about every 5 seconds). Empty or unreadable files are removed.
    private func recoverUnfinishedRecordings() async {
        let files = RecordingFolder.leftovers()
        guard !files.isEmpty else { return }
        var recovered = 0
        for file in files {
            let duration = (try? await AVURLAsset(url: file).load(.duration))?.seconds ?? 0
            guard duration >= 0.5 else {
                // Nothing playable was written: safe to remove.
                try? FileManager.default.removeItem(at: file)
                continue
            }
            guard let ready = await markedIfFree(file) else { continue }   // backgrounded again: next launch
            if (try? await PhotoLibrary.saveVideo(ready)) != nil {
                recovered += 1
            } else {
                // Photos refused (often a full disk). The clip is kept for the next launch, never deleted.
                AppLog.warning("Recovered clip could not be saved yet; kept for next launch", .video)
                if ready != file { try? FileManager.default.removeItem(at: file) }
            }
        }
        AppLog.info("recovery: \(files.count) leftover, \(recovered) saved", .video)
        if recovered > 0 {
            message = recovered == 1
                ? "Recovered 1 unfinished recording to Photos."
                : "Recovered \(recovered) unfinished recordings to Photos."
        }
    }

    /// Called when Lucent comes back to the foreground: if microphone access was just allowed
    /// in Settings, video picks it up without switching modes.
    func refreshMicrophone() async {
        guard mode == .video, !hasMicrophone, !isRecordingBusy, !isSwitchingLens,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let lens = selectedLens else { return }
        await reconfigure(lens: lens, mode: .video, video: videoSettings, audio: true)
    }

    /// Playback copies from earlier launches (each is also in Photos) are removed at start.
    private static func removeStaleClips() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: caches.path)) ?? []
        for name in names where name.hasPrefix("LastClip-") && name.hasSuffix(".mov") {
            try? FileManager.default.removeItem(at: caches.appendingPathComponent(name))
        }
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%02d:%02d", minutes, secs)
    }

    private func joined(_ first: String?, _ second: String) -> String {
        [first, second].compactMap { $0 }.joined(separator: " ")
    }

    // MARK: - Camera Control button

    /// Puts EV, ISO, shutter and focus on the Camera Control button for the current lens.
    /// Button changes go through the same methods as the dial.
    private func installCameraControls() async {
        let handlers = CameraControls.Handlers(
            ev: { value in Task { @MainActor in self.setExposureBias(value) } },
            iso: { index in Task { @MainActor in self.setIso(index: index) } },
            shutter: { index in Task { @MainActor in self.setShutter(index: index) } },
            focus: { value in Task { @MainActor in self.setManualFocus(value) } },
            fullscreen: { open in Task { @MainActor in self.cameraControlsOpen = open } },
            activated: { Task { @MainActor in self.showValuesOnCameraControl() } })
        let controls = CameraControls(
            evRange: evRange,
            isoLabels: isoStops.map { "\(Int($0.rounded()))" },
            shutterLabels: shutterStops.map(\.label),
            handlers: handlers)
        if await service.installControls(controls) {
            cameraControls = controls
            showValuesOnCameraControl()
        } else {
            cameraControls = nil
        }
    }

    private func showValuesOnCameraControl() {
        cameraControls?.show(.init(
            ev: evValue,
            isoIndex: isoStops.isEmpty ? nil : isoIndex,
            shutterIndex: shutterStops.isEmpty ? nil : shutterIndex,
            focus: lensPosition))
    }

    // MARK: - Looks

    /// Loads the selected look (if any) and sends it to the viewfinder.
    func chooseLook(_ id: String?) async {
        looks.select(id)
        await applySelectedLook()
    }

    private func applySelectedLook() async {
        guard let entry = looks.selected else {
            activeLook = nil
            lookImage = nil
            service.analyzer.setLook(nil)
            return
        }
        let url = entry.url
        let id = entry.id
        do {
            let cube = try await Task.detached(priority: .userInitiated) {
                try LookLoader.load(url: url, id: id)
            }.value
            activeLook = cube
            service.analyzer.setLook(cube)
        } catch {
            message = "Could not load the look: \(error.localizedDescription)"
            looks.select(nil)
            activeLook = nil
            lookImage = nil
            service.analyzer.setLook(nil)
        }
    }

    // MARK: - Scene profiles

    /// Short text for the viewfinder badge, e.g. "Night · held still" or "Action · edited".
    var profileStatus: String? {
        guard let profile = activeProfile else { return nil }
        var parts = [Self.shortName(profile)]
        if profile.steadyShutterSeconds != nil { parts.append(motion.isSteady ? "still" : "handheld") }
        if priorityShutter != nil, let held = priorityHeld, let shutter = priorityShutter, shutter < held * 0.9 {
            parts.append("faster shutter")
        }
        if let held = priorityHeld, let preferred = priorityPreferred, held > preferred * 1.1 {
            parts.append("dim light 1/\(Int((1 / held).rounded())) s")
        }
        if priorityLimit == .tooBright { parts.append("too bright") }
        if priorityLimit == .tooDark { parts.append("too dark") }
        if !overridden.isEmpty { parts.append("edited") }
        return parts.joined(separator: " · ")
    }

    /// A short label for the Scene button and badge.
    static func shortName(_ profile: SceneProfile) -> String {
        switch profile.kind {
        case .snowBeach: return "Snow"
        case .action: return "Action"
        case .night: return "Night"
        case .backlitPortrait: return "Backlit"
        default: return profile.name
        }
    }

    /// Applies a profile (nil = none). Everything returns to automatic first, so a profile
    /// only ever changes what it lists.
    /// `remember: false` resets without changing the saved choice (used when video mode takes over).
    func applyProfile(_ id: String?, remember: Bool = true) async {
        if remember { scenes.setActive(id) }
        await apply(id.flatMap { scenes.profile($0) })
    }

    /// Resets to automatic, then applies one profile (a photo scene, or a video scene expressed
    /// as a profile). Only what the profile lists is changed.
    private func apply(_ profile: SceneProfile?) async {
        AppLog.info("Scene: \(profile?.name ?? "none")", .camera)
        activeProfile = profile
        overridden = []
        stopPriority()
        motion.stop()

        guard status == .running, let caps, let state = exposure else { return }
        var next = ExposureRules.shared.exposureToAuto(state: state)
        next = ExposureRules.shared.resetExposureBias(state: next)
        next = ExposureRules.shared.whiteBalanceToAuto(state: next)
        exposure = next
        exposureRequests.cancelPending()
        biasRequests.cancelPending()
        whiteBalanceRequests.cancelPending()
        await service.setAutoExposure()
        await service.setExposureBias(ev: 0)
        await service.setAutoWhiteBalance()
        await service.setFaceDrivenExposure(false)

        guard let profile = activeProfile else { return }

        if let ev = profile.exposureBiasEv?.doubleValue,
           let current = exposure {
            let outcome = ExposureRules.shared.setExposureBias(state: current, caps: caps, ev: ev)
            if outcome.rejection == nil {
                exposure = outcome.controls
                let value = outcome.controls.exposureBiasEv.requested?.doubleValue ?? ev
                await service.setExposureBias(ev: value)
            }
        }
        if let kelvin = profile.whiteBalanceKelvin?.doubleValue,
           let current = exposure {
            let outcome = ExposureRules.shared.setWhiteBalance(state: current, caps: caps, kelvin: kelvin)
            if outcome.rejection == nil {
                exposure = outcome.controls
                await service.setWhiteBalance(kelvin: kelvin)
            }
        }
        if profile.faceDrivenExposure {
            await service.setFaceDrivenExposure(true)
        }
        if profile.steadyShutterSeconds != nil {
            motion.start()
        }
        startShutterPriority()
    }

    /// Emulated shutter priority: holds the profile's shutter and starts ISO where the meter was.
    /// In light too bright for that shutter even at the lowest ISO, the shutter starts faster.
    private func startShutterPriority() {
        guard let profile = activeProfile,
              !overridden.contains(.iso), !overridden.contains(.shutter),
              let held = SceneEngine.shared.heldShutter(
                  profile: profile, steady: motion.isSteady,
                  focalLength35mm: selectedLens?.focalLength35mm.map { KotlinDouble(value: $0) })?.doubleValue,
              let caps, let isoRange = caps.manual.iso, let shutterRange = caps.manual.shutterSeconds,
              let state = exposure else {
            stopPriority()
            return
        }
        let meteredIso = state.iso.applied?.doubleValue ?? 100
        let meteredShutter = state.shutterSeconds.applied?.doubleValue ?? held
        let step = SceneEngine.shared.startingExposure(
            meteredIso: meteredIso, meteredShutter: meteredShutter, heldShutter: held,
            isoRange: isoRange, shutterRange: shutterRange, maxIso: profile.maxIso)
        priorityHeld = held
        priorityPreferred = held
        priorityShutter = step.shutterSeconds
        priorityIso = step.iso
        priorityLimit = step.limit
        sendPriorityExposure(iso: step.iso, shutter: step.shutterSeconds)
    }

    /// Each meter reading nudges ISO, then shutter, towards the metered exposure.
    private func followMeter(_ reading: ExposureReading) {
        guard let held = priorityHeld, let shutter = priorityShutter, let iso = priorityIso,
              let profile = activeProfile,
              let isoRange = caps?.manual.iso, let shutterRange = caps?.manual.shutterSeconds else { return }
        let step = SceneEngine.shared.nextExposure(
            currentIso: iso, currentShutter: shutter, heldShutter: held,
            meterOffsetEv: reading.meterOffset, isoRange: isoRange, shutterRange: shutterRange,
            maxIso: profile.maxIso)
        if step.limit != priorityLimit { priorityLimit = step.limit }
        // Dim light: Action slows towards 1/250 s rather than going dark, and back when it can.
        if let preferred = priorityPreferred {
            let adapted = SceneEngine.shared.adaptHeld(
                held: held, preferred: preferred, dimLimit: SceneEngine.shared.dimLightShutter(profile: profile),
                step: step, isoRange: isoRange, maxIso: profile.maxIso)
            if abs(adapted - held) > held * 0.01 {
                priorityHeld = adapted
                AppLog.info("Scene shutter \(adapted > held ? "slowed" : "restored") to 1/\(Int((1 / adapted).rounded())) s for the light", .camera)
            }
        }
        let moved = abs(log2(step.iso / iso)) + abs(log2(step.shutterSeconds / shutter))
        guard moved > 0.05 else { return }
        priorityIso = step.iso
        priorityShutter = step.shutterSeconds
        sendPriorityExposure(iso: step.iso, shutter: step.shutterSeconds)
    }

    private func stopPriority() {
        priorityHeld = nil
        priorityPreferred = nil
        priorityShutter = nil
        priorityIso = nil
        priorityLimit = .withinRange
    }

    private func sendPriorityExposure(iso: Double, shutter: Double) {
        guard let caps, let state = exposure else { return }
        let withShutter = ExposureRules.shared.setShutter(state: state, caps: caps, seconds: shutter).controls
        let outcome = ExposureRules.shared.setIso(state: withShutter, caps: caps, iso: iso)
        guard outcome.rejection == nil else { return }
        exposure = outcome.controls
        exposureRequests.submit { [service] in await service.setCustomExposure(iso: iso, shutterSeconds: shutter) }
    }

    /// The user took a control into their own hands: the profile stops driving it.
    private func userOverride(_ controls: Set<Control>) {
        guard activeProfile != nil else { return }
        overridden.formUnion(controls)
        if controls.contains(.iso) || controls.contains(.shutter) {
            stopPriority()
            motion.stop()
        }
    }

    // MARK: - Capture

    func capture() async {
        guard mode == .photo, status == .running, !isCapturing else { return }
        isCapturing = true
        // Focus still moving (just after a tap or a lens change): wait for it, at most 0.5 s,
        // so the shot is not taken mid-search.
        var waited = 0
        while isAdjustingFocus && waited < 5 {
            try? await Task.sleep(for: .milliseconds(100))
            waited += 1
        }
        if waited > 0 { AppLog.debug("Shutter waited \(waited * 100) ms for focus", .photo) }
        var photo: CapturedPhoto
        do {
            // Lightest processing only for exposures set by hand. When a scene profile drives
            // exposure, iOS's fuller noise reduction is kept (it matters most at high ISO).
            let profileDriven = priorityShutter != nil
            photo = try await service.capturePhoto(prioritizeSpeed: isExposureManual && !profileDriven)
        } catch {
            isCapturing = false
            message = error.localizedDescription
            return
        }
        // The camera is free again as soon as the photo exists; saving happens after.
        isCapturing = false
        // Free version: the mark is drawn into the photo before anything is saved or previewed.
        if !isPro {
            let original = photo
            let stamped = await Task.detached(priority: .userInitiated) { Watermark.stamp(original) }.value
            if let stamped {
                photo = stamped
            } else {
                AppLog.warning("Watermark could not be added to a photo", .photo)
            }
        }
        // The session preview appears now, so the thumbnail shows this photo straight away.
        var shotID: UUID?
        if let data = photo.processed ?? photo.raw {
            shotID = await sessions.beginPhoto(data)
        }
        do {
            let assetID = try await PhotoLibrary.save(photo)
            if let shotID { sessions.setAsset(assetID, for: shotID) }
            AppLog.info("Photo saved (\(photo.raw == nil ? "HEIF" : "RAW + HEIF"))", .photo)
            savedCount += 1
            let kind = photo.raw == nil ? "" : (format == .proRaw ? "ProRAW + HEIF · " : "RAW + HEIF · ")
            message = "Saved to Photos · \(kind)\(savedCount) this session"
        } catch {
            if let shotID { sessions.discard(shotID) }
            message = error.localizedDescription
            return
        }

        // Optional: a separate copy with the look applied. The original above is untouched.
        if let cube = activeLook, looks.saveBakedCopy, let processed = photo.processed {
            let baked = await Task.detached(priority: .utility) {
                LookRenderer.bake(processed, with: cube)
            }.value
            if let baked {
                do {
                    try await PhotoLibrary.saveImage(baked)
                    message = "Saved original + copy with \(cube.name)"
                } catch {
                    message = error.localizedDescription
                }
            } else {
                message = "Saved original. The copy with \(cube.name) could not be made."
            }
        }
    }

    // MARK: - Private

    /// Sends ISO and shutter from the shared rules' state. Both are always sent together.
    private func applyExposure(_ outcome: ControlOutcome) {
        guard outcome.rejection == nil else { return refuse() }
        let previous = exposure
        let next = outcome.controls
        noteStep(from: previous?.iso.requested?.doubleValue, to: next.iso.requested?.doubleValue)
        noteStep(from: previous?.shutterSeconds.requested?.doubleValue, to: next.shutterSeconds.requested?.doubleValue)
        exposure = next
        guard let iso = shown(next.iso), let shutter = shown(next.shutterSeconds) else { return }
        exposureRequests.submit { [service] in await service.setCustomExposure(iso: iso, shutterSeconds: shutter) }
    }

    private func refuse() {
        message = "Not available on this lens."
    }

    private func noteStep(from old: Double?, to new: Double?) {
        if old != new { stepTick += 1 }
    }

    private func applied(_ control: Shared.Control?) -> Double? {
        control?.applied?.doubleValue
    }

    /// What a slider should show: the requested value when manual, otherwise what the camera did.
    private func shown(_ control: Shared.Control?) -> Double? {
        control?.requested?.doubleValue ?? control?.applied?.doubleValue
    }

    /// "P" when the active profile set this control and the user has not changed it.
    private func profileBadge(_ control: Control, fallback: String) -> String {
        guard let profile = activeProfile, !overridden.contains(control) else { return fallback }
        let sets: Bool
        switch control {
        case .iso, .shutter: sets = profile.shutterPrioritySeconds != nil
        case .ev: sets = profile.exposureBiasEv != nil
        case .wb: sets = profile.whiteBalanceKelvin != nil
        case .focus: sets = false
        }
        return sets ? "P" : fallback
    }

    private func badge(_ control: Shared.Control?) -> String {
        guard let control else { return "–" }
        switch control.mode {
        case .manual: return "M"
        case .locked: return "L"
        case .unavailable: return "–"
        default: return "A"
        }
    }

    private func isAvailable(_ control: Shared.Control?) -> Bool {
        guard let control else { return false }
        return control.mode != .unavailable
    }

    private func nearestIndex(in values: [Double], to target: Double?) -> Int {
        guard let target, target > 0, !values.isEmpty else { return 0 }
        var best = 0
        var bestDistance = Double.infinity
        for (index, value) in values.enumerated() where value > 0 {
            let distance = abs(log(value / target))
            if distance < bestDistance {
                bestDistance = distance
                best = index
            }
        }
        return best
    }

    private func enterAutoFocusState() {
        focusMode = .auto
        tapPoint = nil
        updatePeaking()
    }

    /// Peaking runs only in manual focus, when switched on, while the camera is live.
    private func updatePeaking() {
        let level = (focusMode == .manual && status == .running) ? peaking.level : nil
        service.analyzer.setPeaking(level)
        if level == nil { peakingImage = nil }
    }

    /// Camera events worth keeping. The ten-per-second meter readings are left out.
    private static func logEvent(_ event: CameraEvent) {
        switch event {
        case .exposure, .focus, .audioLevel:
            break
        case .interrupted(let reason):
            AppLog.warning("Camera interrupted: \(reason)", .camera)
        case .interruptionEnded:
            AppLog.info("Camera interruption ended", .camera)
        case .runtimeError(let text):
            AppLog.error("Camera runtime error: \(text)", .camera)
        case .pressure(let note):
            AppLog.info("Heat notice: \(note ?? "back to normal")", .camera)
        case .thermal(let level):
            AppLog.info("Thermal level: \(level)", .camera)
        case .thermalShutdown:
            AppLog.error("Thermal shutdown: iOS is stopping the camera", .camera)
        case .focusReturnedToAuto:
            AppLog.debug("Focus and exposure reset to automatic", .camera)
        case .recordingStarted:
            AppLog.info("Recording started", .video)
        case .recordingFinished(let file, let problem):
            if file != nil { AppLog.info("Recording finished with a file", .video) }
            else { AppLog.error("Recording finished without a file: \(problem ?? "no reason given")", .video) }
        }
    }

    private func listenForEvents() {
        guard eventTask == nil else { return }
        service.analyzer.onPeaking = { [weak self] frame in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let active = self.peaking != .off && self.focusMode == .manual && self.status == .running
                self.peakingImage = active ? frame?.image : nil
            }
        }
        service.analyzer.onLook = { [weak self] frame in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.lookImage = self.activeLook == nil ? nil : frame?.image
            }
        }
        service.analyzer.onFalseColor = { [weak self] frame in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.falseColorImage = self.falseColor ? frame?.image : nil
            }
        }
        service.analyzer.onHistogram = { [weak self] histogram in
            Task { @MainActor [weak self] in
                self?.histogram = histogram
            }
        }
        let events = service.events
        eventTask = Task { [weak self] in
            for await event in events {
                self?.handle(event)
            }
        }
    }

    private func handle(_ event: CameraEvent) {
        Self.logEvent(event)
        switch event {
        case .interrupted(let reason):
            status = .paused(reason)
            updatePeaking()
        case .interruptionEnded:
            if case .paused = status { status = .running }
            updatePeaking()
        case .runtimeError:
            // iOS's own wording ("Cannot Complete Action") explains nothing; the camera restarts by itself.
            message = isRecordingBusy || recordingPhase != .idle
                ? "The camera stopped for a moment. Your video is saved up to that point; record again to continue."
                : "The camera restarted. You can keep shooting."
        case .pressure(let note):
            pressureNote = note
        case .thermal(let level):
            let next: AnalysisLoad = level >= .critical ? .paused : (level >= .serious ? .reduced : .normal)
            guard next != analysisLoad else { return }
            analysisLoad = next
            service.analyzer.setLoad(next)
            if next == .paused {
                peakingImage = nil
                falseColorImage = nil
                lookImage = nil
            }
            AppLog.info("analysis load \(String(describing: next)) at thermal level \(level.rawValue)", .video)
        case .thermalShutdown:
            if isRecordingBusy {
                // Save what was recorded before the phone shuts the camera down.
                AppLog.error("thermal shutdown while recording; stopping", .video)
                Task { await stopRecording() }
            }
        case .focus(let position, let adjusting):
            isAdjustingFocus = adjusting
            if focusMode == .auto { lensPosition = position }
        case .focusReturnedToAuto:
            enterAutoFocusState()
        case .exposure(let reading):
            meterOffset = reading.meterOffset
            lastReading = reading
            guard let state = exposure else { return }
            exposure = ExposureRules.shared.reportApplied(
                state: state,
                iso: KotlinDouble(value: reading.iso),
                shutterSeconds: KotlinDouble(value: reading.shutterSeconds),
                exposureBiasEv: nil,
                whiteBalanceKelvin: KotlinDouble(value: reading.kelvin))
            followMeter(reading)
        case .audioLevel(let level):
            audioLevel = level
        case .recordingStarted:
            advance(.started)
        case .recordingFinished(let file, let problem):
            Task { await recordingFinished(file, problem: problem) }
        }
    }
}
