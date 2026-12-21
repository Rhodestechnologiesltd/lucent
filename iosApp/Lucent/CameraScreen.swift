import AVKit
import Shared
import SwiftUI
import UIKit

/// Viewfinder: live preview with histogram, a row of control chips (focus, ISO, shutter,
/// EV, white balance), one adjustment bar for the selected control, lens picker and shutter.
struct CameraScreen: View {
    @State private var model = CameraModel()
    @State private var showingCapabilities = false
    @State private var showingLooks = false
    @State private var showingScenes = false
    @State private var showingVideoSettings = false
    @State private var showingClip = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var shutterPresses = 0
    @State private var flash = false
    @State private var lastBackLensID: String?
    @State private var showingSessions = false
    @State private var store = SubscriptionManager.shared
    /// The paywall is shown once, before the camera starts, on the very first launch.
    @AppStorage("lucent.onboarded") private var onboarded = false
    @State private var paywall: PaywallView.Reason?
    @State private var viewing: SessionGalleryView.Opened?
    /// Scene suggestions are offered, never applied without a tap. They can be turned off in ⋯.
    @AppStorage("lucent.suggestions") private var suggestionsOn = true
    @State private var tracker = SuggestionTracker()
    @State private var suggestion: Suggestion?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Clean by default: the manual controls, histogram, status line and formats appear only after
    /// a tap on the sliders button, and hide again whenever Lucent goes to the background. Manual
    /// values set in the panel stay applied while it is hidden ("Manual on · Reset" shows that).
    @State private var proControls = false
    /// Bumped by every touch on the panel; the panel closes 5 s after the last one.
    @State private var panelActivity = 0
    /// Peaking and false colour stay on screen after the panel closes by itself; they go when the
    /// sliders button closes the panel or Lucent goes to the background.
    @State private var proOverlays = false
    /// Full screen by default; "Show whole photo" in the ⋯ menu shows the exact 3:4 frame instead.
    @AppStorage("lucent.fullScreen") private var fullScreen = true

    var body: some View {
        ZStack {
            Palette.matte.ignoresSafeArea()
            if fullScreen {
                // The picture fills the screen; controls float on it inside the safe area.
                // Photos stay 3:4, so a little of each side is saved beyond what is shown.
                previewLayers
                    .ignoresSafeArea()
                VStack(spacing: 0) {
                    topBar
                    pictureOverlays
                    messageLine
                    floatingControls
                }
            } else {
                // The whole 3:4 photo at full width: what you see is exactly what is saved.
                VStack(spacing: 0) {
                    ZStack {
                        previewLayers
                        pictureOverlays
                            .padding(.top, 48)
                            .padding(.bottom, proControls ? 290 : 186)
                    }
                    .aspectRatio(3.0 / 4.0, contentMode: .fit)
                    .clipped()
                    .overlay(alignment: .top) { topBar }
                    .overlay(alignment: .bottom) { floatingControls }
                    .layoutPriority(1)
                    belowPicture
                }
            }
        }
        .preferredColorScheme(.dark)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .task {
            store.start()
            if !store.isPro { proControls = false }
            if onboarded {
                await model.start()
                await model.enforceFreeTier()
            } else {
                paywall = .onboarding
            }
        }
        .fullScreenCover(item: $paywall) { reason in
            PaywallView(reason: reason) {
                if reason == .onboarding {
                    onboarded = true
                    Task {
                        await model.start()
                        await model.enforceFreeTier()
                    }
                }
            }
        }
        .onChange(of: model.paywallRequest) { _, request in
            guard let request else { return }
            model.paywallRequest = nil
            // A sheet (video settings) may still be closing; present once it has gone.
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                paywall = request
            }
        }
        .onChange(of: store.isPro) { _, isPro in
            if !isPro {
                proControls = false
                Task { await model.enforceFreeTier() }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // Picks up microphone access granted in Settings while Lucent was in the background.
            if phase == .active {
                model.sessions.noteActive()
                Task { await model.refreshMicrophone() }
            } else if phase == .background {
                model.sessions.noteBackground()
                proControls = false
                proOverlays = false
            }
        }
        // Camera Control click and the volume buttons take a photo, as in the Camera app.
        .onCameraCaptureEvent { event in
            guard event.phase == .ended else { return }
            if model.mode == .video {
                Task { await model.toggleRecording() }
            } else {
                takePhoto()
            }
        }
        .sheet(isPresented: $showingCapabilities, onDismiss: {
            Task { await model.resume() }
        }) {
            CapabilityView()
        }
        .sheet(isPresented: $showingLooks) {
            LooksView(model: model)
        }
        .sheet(isPresented: $showingScenes) {
            ScenesView(model: model)
        }
        .sheet(isPresented: $showingVideoSettings) {
            VideoSettingsView(model: model)
        }
        .sheet(isPresented: $showingSessions) {
            SessionGalleryView(library: model.sessions)
        }
        .fullScreenCover(item: $viewing) { opened in
            PhotoViewer(library: model.sessions, items: opened.items, start: opened.start) {
                viewing = nil
                Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    showingSessions = true
                }
            }
        }
        .task(id: suggestionsOn) {
            guard suggestionsOn else {
                suggestion = nil
                return
            }
            while !Task.isCancelled {
                evaluateSuggestion()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        .sheet(isPresented: $showingClip) {
            if let clip = model.lastClip { ClipPlayerView(url: clip) }
        }
        .sensoryFeedback(.impact(weight: .heavy), trigger: model.recordingPhase == .recording)
        .sensoryFeedback(.impact(weight: .medium), trigger: shutterPresses)
        .sensoryFeedback(.selection, trigger: model.selectedLens?.id)
        .sensoryFeedback(.selection, trigger: model.focusMode)
        // Stops are felt through the dial itself; this one marks a format change.
        .sensoryFeedback(.selection, trigger: model.format)
        .sensoryFeedback(.selection, trigger: model.activeControl)
    }

    // MARK: - Top bar

    private var topBar: some View {
        Group {
            if model.isRecordingBusy {
                recordingBar
            } else {
                idleBar
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 48)
    }

    private var idleBar: some View {
        HStack(spacing: 8) {
            if proControls {
                Text(statusLine)
                    .font(LucentFont.status)
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Palette.scrim, in: Capsule())
            } else {
                simpleStatus
            }
            Spacer(minLength: 8)
            if proControls {
                if model.mode == .video {
                    TopButton(title: (model.videoSetup?.applied ?? model.videoSettings).summary,
                              isActive: !(model.videoSetup?.notes.isEmpty ?? true)) {
                        showingVideoSettings = true
                    }
                    .accessibilityLabel("Video settings")
                    .accessibilityValue(videoDescription)
                } else {
                    TopButton(title: model.format.label, isActive: model.format != .heif) {
                        Task { await model.cycleFormat() }
                    }
                    .accessibilityLabel("File format")
                    .accessibilityValue(formatDescription)
                    .accessibilityHint("Switches between HEIF, RAW and ProRAW")
                }
            }
            if model.mode == .video, model.lastClip != nil {
                Button {
                    showingClip = true
                } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Palette.ink)
                        .frame(width: 36, height: 36)
                        .background(Palette.scrim, in: Circle())
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Play last clip")
            }
            moreMenu
            proToggle
        }
    }

    /// While recording the top bar is the tally: REC, timecode, and space left (amber when low).
    private var recordingBar: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            HStack(spacing: 8) {
                let blinkOff = model.recordingPhase == .recording && !reduceMotion
                    && Int(context.date.timeIntervalSince1970 * 2) % 2 == 0
                Circle().fill(Palette.record).frame(width: 9, height: 9)
                    .opacity(blinkOff ? 0.35 : 1)
                Text(recordingWord)
                    .font(.system(.footnote, weight: .bold))
                    .foregroundStyle(Palette.record)
                if model.recordingPhase == .recording {
                    Text(CameraModel.duration(model.recordingStartedAt.map { context.date.timeIntervalSince($0) } ?? 0))
                        .font(LucentFont.timecode)
                        .foregroundStyle(Palette.ink)
                }
                if model.micMuted {
                    Image(systemName: "mic.slash.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Palette.warning)
                        .accessibilityLabel("Microphone muted")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Palette.scrim, in: Capsule())
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .trailing) {
                if model.recordingPhase == .recording, let left = minutesLeft(now: context.date) {
                    if left < 10 {
                        Label("\(left) min left", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(.caption, weight: .semibold))
                            .foregroundStyle(Palette.onPlate)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Palette.warning, in: RoundedRectangle(cornerRadius: 6))
                    } else {
                        Text("\(left) min left")
                            .font(.system(.caption).monospacedDigit())
                            .foregroundStyle(Palette.ink)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Palette.scrim, in: Capsule())
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Recording")
    }

    private var recordingWord: String {
        switch model.recordingPhase {
        case .starting: return "STARTING"
        case .stopping: return "STOPPING"
        case .saving: return "SAVING"
        default: return "REC"
        }
    }

    /// Space left counts down as the file grows (estimated when recording starts).
    private func minutesLeft(now: Date) -> Int? {
        guard let minutesLeft = model.minutesLeft else { return nil }
        let elapsed = model.recordingStartedAt.map { Int(now.timeIntervalSince($0) / 60) } ?? 0
        return max(0, minutesLeft - elapsed)
    }

    /// Simple mode while recording: what is being recorded, and why the lens can't change.
    private var recordingInfoLine: some View {
        let video = model.videoSetup?.applied ?? model.videoSettings
        var parts = [video.summary.replacingOccurrences(of: "·", with: " · ")]
        if let preset = model.activeVideoPreset { parts.append(CameraModel.shortVideoName(preset)) }
        if model.micMuted { parts.append("Mic off") }
        return Text(parts.joined(separator: "  ·  "))
            .font(.system(.footnote).monospacedDigit())
            .foregroundStyle(Palette.quiet)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.horizontal, 16)
    }

    /// Looks, level guide, false colour and camera info, out of the way until needed.
    private var moreMenu: some View {
        Menu {
            Button {
                showingLooks = true
            } label: {
                Label(model.activeLook.map { "Look: \($0.name)" } ?? "Looks", systemImage: "camera.filters")
            }
            Toggle("Level guide", isOn: Binding(get: { model.showLevel }, set: { model.showLevel = $0 }))
            if proControls {
                Toggle("False colour", isOn: Binding(get: { model.falseColor }, set: { model.falseColor = $0 }))
            }
            Toggle("Show whole photo (3:4)", isOn: Binding(get: { !fullScreen }, set: { fullScreen = !$0 }))
            Toggle("Scene suggestions", isOn: $suggestionsOn)
            Divider()
            Button {
                paywall = store.isPro ? .settings : .watermark
            } label: {
                Label(store.isPro ? "Lensora Pro · Active" : "Lensora Pro · Remove watermark", systemImage: "sparkles")
            }
            Divider()
            Button {
                Task {
                    await model.pause()
                    showingCapabilities = true
                }
            } label: {
                Label("Camera info and logs", systemImage: "info.circle")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Palette.ink)
                .frame(width: 36, height: 36)
                .background(Palette.scrim, in: Circle())
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel("More")
        .accessibilityHint("Looks, level guide, false colour and camera information")
    }

    /// Simple mode's top-left: nothing, unless something non-default would surprise a casual user.
    @ViewBuilder
    private var simpleStatus: some View {
        if hasManualSettings {
            Button {
                for control in Control.allCases where model.chip(control).badge == "M" {
                    model.setAuto(control)
                }
            } label: {
                Label("Manual on · Reset", systemImage: "arrow.counterclockwise")
                    .font(.system(.caption, weight: .semibold))
                    .foregroundStyle(Palette.onPlate)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 28)
                    .background(Palette.warning, in: Capsule())
                    .frame(minHeight: 44)
            }
            .accessibilityLabel("Manual settings are on")
            .accessibilityHint("Returns focus, exposure and white balance to automatic")
        } else {
            if !simpleLine.isEmpty {
                Text(simpleLine)
                    .font(LucentFont.status)
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Palette.scrim, in: Capsule())
            }
        }
    }

    /// True when the user set focus, exposure or white balance by hand (scene presets don't count).
    private var hasManualSettings: Bool {
        Control.allCases.contains { model.chip($0).badge == "M" }
    }

    /// Only what changes the saved file: a non-HEIF format, or the video format.
    private var simpleLine: String {
        if model.mode == .video { return (model.videoSetup?.applied ?? model.videoSettings).summary }
        return model.format == .heif ? "" : model.format.label
    }

    private var proToggle: some View {
        Button {
            if !store.isPro && !proControls {
                paywall = .manualControls
                return
            }
            setPanel(open: !proControls)
            proOverlays = proControls
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(proControls ? Palette.onPlate : Palette.ink)
                .frame(width: 36, height: 30)
                .background(proControls ? Palette.plate : Palette.scrim, in: RoundedRectangle(cornerRadius: 8))
                .frame(minWidth: 44, minHeight: 44)
        }
        .disabled(model.isRecordingBusy)
        .accessibilityLabel("Pro controls")
        .accessibilityValue(proControls ? "Shown" : "Hidden")
        .accessibilityHint("Shows manual focus, ISO, shutter, white balance, histogram and formats")
    }

    private var videoDescription: String {
        let video = model.videoSetup?.applied ?? model.videoSettings
        return "\(video.resolution.label), \(video.fps) frames per second, \(video.stabilization.label) stabilisation, \(video.codec.label)"
    }

    private var formatDescription: String {
        switch model.format {
        case .heif: return "HEIF only"
        case .raw: return "RAW plus HEIF, 12 megapixels"
        case .proRaw: return "ProRAW plus HEIF, 48 megapixels"
        }
    }

    private var statusLine: String {
        guard let lens = model.selectedLens else { return "LENSORA" }
        var parts = [model.focusLabel, model.exposureLabel, lens.name.uppercased()]
        if let focal = lens.focalLength35mm { parts.append("\(Int(focal.rounded())) mm") }
        parts.append("f/\(Fmt.trim(lens.fNumber, 2))")
        return parts.joined(separator: " · ")
    }

    // MARK: - Viewfinder

    /// The live picture and everything drawn in its coordinates (focus square, peaking, level,
    /// recording frame). Full screen fills the display; otherwise the whole 3:4 photo is shown.
    private var previewLayers: some View {
        ZStack {
            CameraPreview(session: model.service.session, fill: fullScreen) { devicePoint, viewPoint in
                model.focus(atDevicePoint: devicePoint, viewPoint: viewPoint)
            }

            // Look preview sits over the live feed; taps still reach the preview underneath.
            if let look = model.lookImage {
                analysisImage(look)
            }
            if proOverlays, let falseColor = model.falseColorImage {
                analysisImage(falseColor)
            }
            if proOverlays, let peaking = model.peakingImage {
                analysisImage(peaking)
            }

            if let point = model.tapPoint {
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Palette.focus, lineWidth: 1.5)
                    .frame(width: 72, height: 72)
                    .position(point)
                    .allowsHitTesting(false)
            }

            if model.showLevel && model.status == .running {
                LevelGuideView(monitor: model.level)
            }

            if flash || model.isSwitchingLens {
                Color.black.opacity(model.isSwitchingLens ? 0.4 : 0.7)
                    .allowsHitTesting(false)
            }

            // Recording only: a red frame round the picture, with REC and time in the top bar.
            if model.recordingPhase == .recording {
                Rectangle()
                    .strokeBorder(Palette.record, lineWidth: 3)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .task(id: model.tapID) {
            let id = model.tapID
            guard id > 0 else { return }
            try? await Task.sleep(for: .seconds(1.5))
            model.clearTapMarker(id: id)
        }
    }

    /// Peaking, false colour and look images are scaled exactly like the preview layer
    /// (fill or fit, centred), without changing the size of the layout around them.
    private func analysisImage(_ image: CGImage) -> some View {
        Color.clear
            .overlay {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: fullScreen ? .fill : .fit)
            }
            .clipped()
            .allowsHitTesting(false)
    }

    /// Histogram, meters, scene and look badges, warnings and the false-colour legend.
    private var pictureOverlays: some View {
        ZStack {
            VStack(spacing: 8) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        if proControls, let histogram = model.histogram, model.status == .running {
                            HistogramView(histogram: histogram)
                        }
                        if model.mode == .video && model.status == .running {
                            AudioMeterView(level: model.audioLevel, hasMicrophone: model.hasMicrophone)
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 6) {
                        if let scene = model.profileStatus {
                            Text(scene)
                                .font(.system(.caption2, weight: .semibold))
                                .foregroundStyle(model.priorityLimit == .withinRange ? Palette.ink : Palette.warning)
                                .lineLimit(1)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Palette.scrim, in: RoundedRectangle(cornerRadius: 8))
                                .accessibilityLabel("Scene profile: \(scene)")
                        }
                        // Shown only while the preview is really running (not with ProRes or when paused by heat).
                        if let look = model.activeLook, model.monitoringAvailable, model.analysisLoad != .paused {
                            Text("LOOK PREVIEW · \(look.name)")
                                .font(.system(.caption2, weight: .semibold))
                                .foregroundStyle(Palette.ink)
                                .lineLimit(1)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Palette.scrim, in: RoundedRectangle(cornerRadius: 8))
                                .accessibilityLabel("Look preview: \(look.name). Photos are saved without it.")
                        }
                    }
                }
                if model.telephotoMayBeTooClose {
                    Banner(text: "Too close for 4×? It focuses from about 1.16 m. Try 1×.")
                }
                if let note = model.pressureNote {
                    Banner(text: note)
                }
                if !model.monitoringAvailable {
                    Banner(text: "ProRes: peaking, histogram, false colour and look preview are off. iOS cannot run them alongside ProRes.")
                } else if model.analysisLoad == .paused {
                    Banner(text: "Phone is hot: peaking, false colour and look preview are paused.")
                }
                Spacer()
                if proOverlays && model.falseColor && model.falseColorImage != nil {
                    FalseColorLegend()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            statusOverlay
        }
    }

    // MARK: - Adjustment bar (one control at a time)

    private var adjustmentBar: some View {
        let control = model.activeControl
        let isAuto = model.isAuto(control)
        return HStack(spacing: 10) {
            Button {
                model.setAuto(control)
            } label: {
                Text(autoTitle(control))
                    .font(.system(.caption, weight: .semibold))
                    .foregroundStyle(isAuto ? Palette.onPlate : Palette.ink)
                    .frame(width: 48, height: 32)
                    .background(isAuto ? Palette.plate : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.rule, lineWidth: isAuto ? 0 : 1))
                    .frame(width: 48, height: 44)
            }
            .accessibilityLabel(autoAccessibilityLabel(control))
            .accessibilityAddTraits(isAuto ? .isSelected : [])

            slider(for: control)

            if control == .shutter && model.mode == .video {
                Button {
                    model.setShutterAngle(180)
                } label: {
                    Text("180°")
                        .font(.system(.caption, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                        .frame(width: 48, height: 32)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.rule, lineWidth: 1))
                        .frame(width: 48, height: 44)
                }
                .accessibilityLabel("Set shutter to 180 degrees")
            }

            if control == .focus {
                Button {
                    model.peaking = model.peaking.next
                } label: {
                    Text(model.peaking.label)
                        .font(.system(.caption, weight: .semibold))
                        .foregroundStyle(model.peaking == .off ? Palette.quiet : Palette.focus)
                        .frame(width: 52, height: 32)
                        .overlay(RoundedRectangle(cornerRadius: 6)
                            .stroke(model.peaking == .off ? Palette.rule : Palette.focus, lineWidth: 1))
                        .frame(width: 52, height: 44)
                }
                .accessibilityLabel("Focus peaking")
                .accessibilityValue(peakingDescription)
            } else {
                Text(model.chip(control).value)
                    .font(LucentFont.value)
                    .foregroundStyle(Palette.ink)
                    .frame(minWidth: 56, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 56)
        .overlay(alignment: .top) { Rectangle().fill(Palette.rule).frame(height: 1) }
    }

    @ViewBuilder
    private func slider(for control: Control) -> some View {
        switch control {
        case .focus:
            // 0 = nearest, 100 = farthest lens position (not metres: iOS gives no distance).
            QuickDial(
                count: 101,
                index: Int((model.lensPosition * 100).rounded()),
                spacing: 5,
                isManual: model.focusMode == .manual,
                isMajor: { $0 % 10 == 0 },
                tickLabel: { $0 == 0 ? "NEAR" : ($0 == 100 ? "FAR" : nil) },
                valueText: { model.focusMode == .manual ? "\($0) percent toward far" : "Autofocus, \($0) percent toward far" },
                accessibilityTitle: "Manual focus, near to far"
            ) { model.setManualFocus(Float($0) / 100) }
        case .iso:
            if model.isoStops.count > 1 {
                QuickDial(
                    count: model.isoStops.count,
                    index: model.isoIndex,
                    isManual: model.isExposureManual,
                    isMajor: { DialScales.isFullIsoStop(model.isoStops[$0]) },
                    tickLabel: { "\(Int(model.isoStops[$0].rounded()))" },
                    valueText: { "ISO \(Int(model.isoStops[$0].rounded()))" },
                    accessibilityTitle: "ISO"
                ) { model.setIso(index: $0) }
            } else {
                unavailable("Manual ISO is not available on this lens.")
            }
        case .shutter:
            if model.shutterStops.count > 1 {
                QuickDial(
                    count: model.shutterStops.count,
                    index: model.shutterIndex,
                    isManual: model.isExposureManual,
                    isMajor: { DialScales.isFullShutterStop(model.shutterStops[$0].value) },
                    tickLabel: { model.shutterText(model.shutterStops[$0].value) },
                    valueText: { "\(model.shutterText(model.shutterStops[$0].value)) shutter" },
                    accessibilityTitle: "Shutter speed"
                ) { model.setShutter(index: $0) }
            } else {
                unavailable("Manual shutter speed is not available on this lens.")
            }
        case .ev:
            if model.isExposureManual {
                unavailable("Manual exposure: compensation has no effect. The meter shows how far you are from the camera's exposure.")
            } else {
                let stops = DialScales.evStops(model.evRange)
                QuickDial(
                    count: stops.count,
                    index: nearest(stops, model.evValue),
                    isManual: abs(model.evValue) > 0.01,
                    isMajor: { abs(stops[$0] - stops[$0].rounded()) < 0.01 },
                    tickLabel: { ExposureMath.shared.formatEv(ev: stops[$0]) },
                    valueText: { "\(ExposureMath.shared.formatEv(ev: stops[$0])) EV" },
                    accessibilityTitle: "Exposure compensation"
                ) { model.setExposureBias(stops[$0]) }
            }
        case .wb:
            if model.chip(.wb).available {
                let stops = DialScales.kelvinStops
                QuickDial(
                    count: stops.count,
                    index: nearest(stops, model.kelvinValue),
                    spacing: 8,
                    isManual: !model.isAuto(.wb),
                    isMajor: { $0 % 10 == 0 },
                    tickLabel: { "\(Int(stops[$0]) / 1000)K" },
                    valueText: { "\(Int(stops[$0])) kelvin" },
                    accessibilityTitle: "White balance, warm to cool"
                ) { model.setWhiteBalance(stops[$0]) }
            } else {
                unavailable("Custom white balance is not available on this lens.")
            }
        }
    }

    private func unavailable(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(Palette.quiet)
            .lineLimit(3)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }

    private func nearest(_ stops: [Double], _ value: Double) -> Int {
        stops.indices.min(by: { abs(stops[$0] - value) < abs(stops[$1] - value) }) ?? 0
    }

    private typealias Control = CameraModel.Control

    private func autoTitle(_ control: Control) -> String {
        switch control {
        case .focus: return "AF"
        case .ev: return "0 EV"
        default: return "AUTO"
        }
    }

    private func autoAccessibilityLabel(_ control: Control) -> String {
        switch control {
        case .focus: return "Autofocus"
        case .iso, .shutter: return "Automatic exposure"
        case .ev: return "Reset exposure compensation"
        case .wb: return "Automatic white balance"
        }
    }

    private var peakingDescription: String {
        switch model.peaking {
        case .off: return "Off"
        case .low: return "Low, only the sharpest edges"
        case .medium: return "Medium"
        case .high: return "High, more edges"
        }
    }

    // MARK: - Chips

    private var chipRow: some View {
        HStack(spacing: 4) {
            ForEach(Control.allCases, id: \.self) { control in
                ChipButton(chip: model.chip(control), isSelected: model.activeControl == control) {
                    model.activeControl = control
                }
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
    }

    // MARK: - Status overlay

    @ViewBuilder
    private var statusOverlay: some View {
        switch model.status {
        case .running:
            EmptyView()
        case .starting:
            ProgressView().tint(Palette.quiet)
        case .denied:
            OverlayMessage(
                title: "Camera access is off",
                detail: "Lensora needs the camera to take photos. Images stay on your device.",
                actionTitle: "Open Settings"
            ) {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
        case .paused(let reason):
            OverlayMessage(title: "Camera paused", detail: reason, actionTitle: nil, action: nil)
        case .failed(let text):
            OverlayMessage(title: "Camera unavailable", detail: text, actionTitle: "Try again") {
                Task { await model.start() }
            }
        }
    }

    // MARK: - Controls

    /// Floats on the bottom of the picture: PRO readout and dial, mode, then Scene · shutter · lenses.
    private var floatingControls: some View {
        VStack(spacing: 8) {
            if let suggestion, suggestionsOn, !model.isRecordingBusy {
                suggestionCard(suggestion)
            }
            if proControls {
                VStack(spacing: 0) {
                    chipRow
                    if model.status == .running && !model.cameraControlsOpen {
                        adjustmentBar
                            .padding(.horizontal, 8)
                    }
                }
                .background(Palette.surround.opacity(0.72), in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 8)
                // Any touch on the panel (chips, dial, buttons) keeps it open a little longer.
                .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in panelActivity &+= 1 })
                .task(id: panelActivity) { await closePanelWhenIdle() }
            } else if model.isRecordingBusy {
                recordingInfoLine
                    .background(Palette.scrim, in: Capsule())
                    .padding(.horizontal, 12)
            }

            sceneStrip

            ZStack {
                ModeSwitch(mode: model.mode, isLocked: model.isRecordingBusy || model.isSwitchingLens) { mode in
                    Task { await model.setMode(mode) }
                }
                .padding(.horizontal, 6)
                .background(Palette.scrim, in: Capsule())

                HStack {
                    micButton
                    Spacer()
                    flipButton
                }
                .padding(.horizontal, 20)
            }

            HStack(spacing: 0) {
                // Like the Camera app: the latest shot sits beside the shutter.
                sessionButton
                    .frame(maxWidth: .infinity, alignment: .leading)

                if model.mode == .video {
                    recordButton
                } else {
                    shutterButton
                }

                lensPicker
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, 20)
        }
        .padding(.top, 24)
        .padding(.bottom, 12)
    }

    /// Full screen: short messages ("Saved", errors) float just above the controls.
    @ViewBuilder
    private var messageLine: some View {
        if let message = model.message {
            Text(message)
                .font(.system(.footnote))
                .foregroundStyle(Palette.ink)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Palette.scrim, in: Capsule())
                .padding(.horizontal, 24)
                .padding(.bottom, 4)
        }
    }

    /// The dark band under the 3:4 picture: status and help messages.
    private var belowPicture: some View {
        VStack {
            Text(model.message ?? " ")
                .font(.system(.footnote))
                .foregroundStyle(Palette.quiet)
                .lineLimit(3)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .padding(.top, 12)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var shutterButton: some View {
        Button {
            takePhoto()
        } label: {
            ZStack {
                Circle().stroke(Palette.ink, lineWidth: 3).frame(width: 72, height: 72)
                Circle().fill(Palette.ink).frame(width: 58, height: 58)
            }
            .opacity(model.status == .running && !model.isCapturing ? 1 : 0.4)
        }
        .disabled(model.status != .running || model.isCapturing)
        .accessibilityLabel("Take photo")
    }

    // MARK: - Scene strip

    private struct StripItem: Identifiable, Equatable {
        let id: String
        let title: String
    }

    private static let autoID = "auto"

    /// Photo: Auto plus every scene profile (built-in and your own). Video: Auto plus the presets.
    private var stripItems: [StripItem] {
        let auto = StripItem(id: Self.autoID, title: "Auto")
        if model.mode == .video {
            return [auto] + VideoPresets.shared.all.map {
                StripItem(id: $0.presetId, title: CameraModel.shortVideoName($0))
            }
        }
        return [auto] + model.scenes.records.map {
            StripItem(id: $0.id, title: CameraModel.shortName($0.profile))
        }
    }

    private var activeStripID: String {
        model.mode == .video
            ? (model.activeVideoPresetID ?? Self.autoID)
            : (model.scenes.activeID ?? Self.autoID)
    }

    /// Every scene in one row above the shutter: one tap applies it, before the shot.
    private var sceneStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(stripItems) { item in
                        let selected = item.id == activeStripID
                        Button {
                            selectScene(item.id)
                        } label: {
                            Text(item.title)
                                .font(.system(.footnote, weight: .semibold))
                                .lineLimit(1)
                                .foregroundStyle(selected ? Palette.onPlate : Palette.ink)
                                .padding(.horizontal, 14)
                                .frame(minHeight: 32)
                                .background(selected ? Palette.plate : Palette.scrim, in: Capsule())
                                .frame(minHeight: 44)
                        }
                        .id(item.id)
                        .accessibilityLabel(item.title)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                    // The full list: edit scenes, or video format and presets.
                    Button {
                        if model.mode == .video { showingVideoSettings = true } else { showingScenes = true }
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.ink)
                            .frame(width: 32, height: 32)
                            .background(Palette.scrim, in: Circle())
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(model.mode == .video ? "Video settings and presets" : "Edit scenes")
                }
                .padding(.horizontal, 16)
            }
            .onAppear { proxy.scrollTo(activeStripID, anchor: .center) }
            .onChange(of: activeStripID) { _, id in
                if reduceMotion {
                    proxy.scrollTo(id, anchor: .center)
                } else {
                    withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) }
                }
            }
            .onChange(of: model.mode) { _, _ in proxy.scrollTo(activeStripID, anchor: .center) }
        }
        .disabled(model.isRecordingBusy)
        .opacity(model.isRecordingBusy ? 0.4 : 1)
        .sensoryFeedback(.selection, trigger: activeStripID)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.mode == .video ? "Video presets" : "Scenes")
    }

    private func selectScene(_ id: String) {
        let value = id == Self.autoID ? nil : id
        if model.mode == .video {
            Task { await model.chooseVideoPreset(value) }
        } else {
            Task { await model.applyProfile(value) }
        }
    }

    // MARK: - Session previews

    /// The latest shot of this session; opens every session's previews.
    private var sessionButton: some View {
        Button {
            // Like the Camera app: the latest shot opens straight away. Only this use of the
            // camera is shown; earlier sessions are one tap further, in the grid.
            model.sessions.loadPast()
            let session = model.sessions.current
            let items = session.shots.map { ViewerItem(shot: $0, session: session) }
            if items.isEmpty {
                showingSessions = true
            } else {
                viewing = SessionGalleryView.Opened(items: items, start: 0)
            }
        } label: {
            Group {
                if let shot = model.sessions.lastShot {
                    SessionThumbnail(url: model.sessions.thumbnailURL(shot, in: model.sessions.current),
                                     revision: model.sessions.revision)
                } else {
                    Image(systemName: "photo.stack")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                }
            }
            .frame(width: 40, height: 40)
            .background(Palette.scrim)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.ink.opacity(0.8), lineWidth: 1))
            .frame(width: 44, height: 44)
        }
        .disabled(model.isRecordingBusy)
        .accessibilityLabel("Session previews")
        .accessibilityValue(model.sessions.current.shots.isEmpty ? "Nothing yet" : model.sessions.current.summary)
    }

    // MARK: - Scene suggestions

    private func currentSnapshot() -> SceneSnapshot? {
        guard model.status == .running, !model.isRecordingBusy, !model.isSwitchingLens,
              let reading = model.lastReading, let lens = model.selectedLens else { return nil }
        let histogram = model.histogram
        let shares = histogram.flatMap { SceneSnapshot.shares(fromBins: $0.bins) }
        return SceneSnapshot(
            iso: reading.iso,
            shutterSeconds: reading.shutterSeconds,
            fNumber: lens.fNumber,
            kelvin: reading.kelvin,
            exposureBias: model.evValue,
            highlightsClipped: histogram?.highlightsClipped,
            shadowsClipped: histogram?.shadowsClipped,
            darkShare: shares?.dark,
            hour: Calendar.current.component(.hour, from: Date()),
            isVideo: model.mode == .video,
            isFrontCamera: isFront,
            isManualExposure: model.isExposureManual,
            activeSceneID: model.mode == .video ? model.activeVideoPreset?.presetId : model.activeProfile?.profileId)
    }

    private func evaluateSuggestion() {
        let latest = currentSnapshot().flatMap { SuggestionEngine.suggest($0) }
        let next = tracker.update(latest, now: Date())
        if next != suggestion {
            if reduceMotion {
                suggestion = next
            } else {
                withAnimation(.easeInOut(duration: 0.2)) { suggestion = next }
            }
        }
    }

    private func apply(_ chosen: Suggestion) {
        tracker.dismiss(chosen.id, now: Date())
        suggestion = nil
        AppLog.info("Suggestion applied: \(chosen.id)", .camera)
        switch chosen.action {
        case .sceneProfile(let id):
            Task { await model.applyProfile(id) }
        case .videoPreset(let id):
            Task { await model.chooseVideoPreset(id) }
        case .exposureBias(let step):
            model.setExposureBias(model.evValue + step)
        }
    }

    private func suggestionCard(_ item: Suggestion) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.system(.subheadline, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Text(item.reason)
                    .font(.system(.caption))
                    .foregroundStyle(Palette.quiet)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            Button {
                apply(item)
            } label: {
                Text("Apply")
                    .font(.system(.footnote, weight: .semibold))
                    .foregroundStyle(Palette.onPlate)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 32)
                    .background(Palette.plate, in: Capsule())
                    .frame(minHeight: 44)
            }
            .accessibilityLabel("Apply \(item.title)")
            Button {
                tracker.dismiss(item.id, now: Date())
                suggestion = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.quiet)
                    .frame(width: 32, height: 44)
            }
            .accessibilityLabel("Not now")
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .background(Palette.surround.opacity(0.82), in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 12)
        .transition(.opacity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Suggestion: \(item.title). \(item.reason)")
    }

    /// Video: mute or unmute the microphone, before or during a recording.
    @ViewBuilder
    private var micButton: some View {
        if model.mode == .video && model.hasMicrophone {
            Button {
                Task { await model.setMicMuted(!model.micMuted) }
            } label: {
                Image(systemName: model.micMuted ? "mic.slash.fill" : "mic.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(model.micMuted ? Palette.onPlate : Palette.ink)
                    .frame(width: 40, height: 40)
                    .background(model.micMuted ? Palette.warning : Palette.scrim, in: Circle())
                    .frame(width: 44, height: 44)
            }
            .sensoryFeedback(.impact(weight: .light), trigger: model.micMuted)
            .accessibilityLabel(model.micMuted ? "Unmute microphone" : "Mute microphone")
            .accessibilityValue(model.micMuted ? "Muted" : "On")
        } else {
            // Keeps PHOTO / VIDEO centred.
            Color.clear.frame(width: 44, height: 44)
        }
    }

    private var frontLens: LensOption? { model.lenses.first { $0.kind == "front" } }
    private var isFront: Bool { model.selectedLens?.kind == "front" }

    /// Front ⇄ back. Going back returns to the back lens you were using.
    @ViewBuilder
    private var flipButton: some View {
        if frontLens != nil {
            Button {
                if isFront {
                    let back = model.lenses.first { $0.id == lastBackLensID } ?? model.lenses.first { $0.kind == "wide" }
                    if let back { Task { await model.select(back) } }
                } else if let front = frontLens {
                    lastBackLensID = model.selectedLens?.id
                    Task { await model.select(front) }
                }
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .frame(width: 40, height: 40)
                    .background(Palette.scrim, in: Circle())
                    .frame(width: 44, height: 44)
            }
            .disabled(model.isRecordingBusy || model.isSwitchingLens)
            .opacity(model.isRecordingBusy ? 0.4 : 1)
            .accessibilityLabel(isFront ? "Switch to back camera" : "Switch to front camera")
        }
    }

    /// One segmented control for the back lenses. In video it also works while recording
    /// (a smooth zoom between lenses); in photo mode nothing is recording, so it is always free.
    private var lensPicker: some View {
        HStack(spacing: 2) {
            ForEach(model.lenses.filter { $0.kind != "front" }) { lens in
                LensButton(lens: lens, isSelected: lens == model.selectedLens) {
                    Task { await model.select(lens) }
                }
                .disabled(model.isSwitchingLens)
            }
        }
        .padding(3)
        .background(Palette.scrim, in: RoundedRectangle(cornerRadius: 12))
        .opacity(isFront ? 0 : 1)
        .allowsHitTesting(!isFront)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Lens")
    }

    private var recordButton: some View {
        let phase = model.recordingPhase
        let recording = phase != .idle
        return Button {
            Task { await model.toggleRecording() }
        } label: {
            ZStack {
                Circle().stroke(Palette.ink, lineWidth: 3).frame(width: 72, height: 72)
                RoundedRectangle(cornerRadius: recording ? 6 : 29)
                    .fill(Palette.record)
                    .frame(width: recording ? 30 : 58, height: recording ? 30 : 58)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.12), value: recording)
            }
            .opacity(model.status == .running && phase != .saving && phase != .stopping ? 1 : 0.4)
        }
        .disabled(model.status != .running || phase == .saving || phase == .stopping)
        .accessibilityLabel(recording ? "Stop recording" : "Start recording")
    }

    /// Opens or closes the PRO panel, animated unless Reduce Motion is on.
    private func setPanel(open: Bool) {
        if reduceMotion {
            proControls = open
        } else {
            withAnimation(.easeInOut(duration: 0.12)) { proControls = open }
        }
    }

    /// The panel closes by itself 5 s after the last touch, so the picture stays clean. Manual
    /// values stay applied. With VoiceOver on it stays open: a timer would move focus away.
    private func closePanelWhenIdle() async {
        try? await Task.sleep(for: .seconds(5))
        guard !Task.isCancelled, proControls, !UIAccessibility.isVoiceOverRunning,
              !model.cameraControlsOpen else { return }
        setPanel(open: false)
    }

    private func takePhoto() {
        guard model.status == .running, !model.isCapturing else { return }
        shutterPresses += 1
        Task { await flashPreview() }
        Task { await model.capture() }
    }

    private func flashPreview() async {
        flash = true
        try? await Task.sleep(for: .milliseconds(90))
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { flash = false }
    }
}

// MARK: - Pieces

/// Live brightness histogram. An amber edge marks clipped shadows or highlights
/// (more than 0.5% of the frame pure black or pure white).
private struct HistogramView: View {
    let histogram: HistogramFrame

    var body: some View {
        Canvas { context, size in
            let bins = histogram.bins
            guard !bins.isEmpty else { return }
            let barWidth = size.width / CGFloat(bins.count)
            var path = Path()
            for (index, value) in bins.enumerated() {
                let height = CGFloat(value) * size.height
                path.addRect(CGRect(x: CGFloat(index) * barWidth, y: size.height - height,
                                    width: barWidth, height: height))
            }
            context.fill(path, with: .color(Palette.ink.opacity(0.85)))
            if histogram.shadowsClipped > 0.005 {
                context.fill(Path(CGRect(x: 0, y: 0, width: 3, height: size.height)), with: .color(Palette.warning))
            }
            if histogram.highlightsClipped > 0.005 {
                context.fill(Path(CGRect(x: size.width - 3, y: 0, width: 3, height: size.height)), with: .color(Palette.warning))
            }
        }
        .frame(width: 112, height: 44)
        .padding(6)
        .background(Palette.scrim, in: RoundedRectangle(cornerRadius: 8))
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel("Histogram")
        .accessibilityValue(clippingDescription)
    }

    private var clippingDescription: String {
        switch (histogram.shadowsClipped > 0.005, histogram.highlightsClipped > 0.005) {
        case (true, true): return "Shadows and highlights clipped"
        case (true, false): return "Shadows clipped"
        case (false, true): return "Highlights clipped"
        default: return "No clipping"
        }
    }
}

private struct ChipButton: View {
    let chip: CameraModel.Chip
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                HStack(spacing: 3) {
                    Text(chip.title)
                        .font(LucentFont.label)
                    // Manual and scene-set values are marked with a shape and letter, not a colour.
                    Text(isUserSet ? "▪\(chip.badge)" : chip.badge)
                        .font(.system(.caption2, weight: .bold))
                        .foregroundStyle(isSelected ? Palette.onPlate : (isUserSet ? Palette.ink : Palette.quiet))
                }
                .foregroundStyle(isSelected ? Palette.onPlate.opacity(0.75) : Palette.quiet)
                Text(chip.value)
                    .font(.system(.body, weight: .semibold).monospacedDigit())
                    .foregroundStyle(isSelected ? Palette.onPlate : (chip.available ? Palette.ink : Palette.textDisabled))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(isSelected ? Palette.plate : Color.clear, in: RoundedRectangle(cornerRadius: LucentSize.corner))
        }
        .accessibilityLabel("\(chip.title), \(chip.value), \(badgeDescription)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var isUserSet: Bool { chip.badge == "M" || chip.badge == "P" }

    private var badgeDescription: String {
        switch chip.badge {
        case "M": return "manual"
        case "P": return "set by scene profile"
        case "L": return "locked"
        case "–": return "not available"
        default: return "automatic"
        }
    }
}

/// PHOTO | VIDEO, in the same type and spacing as the rest of the controls.
private struct ModeSwitch: View {
    let mode: CaptureMode
    let isLocked: Bool
    let onSelect: (CaptureMode) -> Void

    var body: some View {
        HStack(spacing: 16) {
            ForEach(CaptureMode.allCases, id: \.self) { item in
                Button {
                    onSelect(item)
                } label: {
                    Text(item == .photo ? "PHOTO" : "VIDEO")
                        .font(.system(.footnote, weight: .semibold))
                        .foregroundStyle(item == mode ? Palette.ink : Palette.quiet)
                        .overlay(alignment: .bottom) {
                            if item == mode { Capsule().fill(Palette.ink).frame(width: 18, height: 2).offset(y: 7) }
                        }
                        .frame(minWidth: 64, minHeight: 36)
                }
                .disabled(isLocked)
                .accessibilityAddTraits(item == mode ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Capture mode")
    }
}

private struct SceneButton: View {
    let title: String
    let isActive: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(.footnote, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 12)
                .frame(minWidth: 64, minHeight: 44)
                .background(Palette.scrim, in: RoundedRectangle(cornerRadius: LucentSize.corner))
                .overlay(RoundedRectangle(cornerRadius: LucentSize.corner)
                    .stroke(isActive ? Palette.ink : Palette.rule, lineWidth: isActive ? 1.5 : 1))
        }
        .accessibilityLabel("Scene profile")
        .accessibilityValue(isActive ? title : "None")
    }
}

private struct TopButton: View {
    let title: String
    let isActive: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(.caption2, weight: .semibold))
                .foregroundStyle(isActive ? Palette.ink : Palette.quiet)
                .padding(.horizontal, 8)
                .frame(minWidth: 44, minHeight: 28)
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .stroke(isActive ? Palette.ink : Palette.rule, lineWidth: isActive ? 1.5 : 1))
                .frame(minHeight: 44)
        }
    }
}

private struct Banner: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .accessibilityHidden(true)
            Text(text)
                .multilineTextAlignment(.leading)
        }
        .font(.system(.footnote, weight: .medium))
        .foregroundStyle(Palette.onPlate)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Palette.warning, in: RoundedRectangle(cornerRadius: LucentSize.corner))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Warning: \(text)")
    }
}

private struct LensButton: View {
    let lens: LensOption
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(lens.label)
                .font(.system(.footnote, weight: .semibold).monospacedDigit())
                .foregroundStyle(isSelected ? Palette.onPlate : Palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: 44, height: 40)
                .background(isSelected ? Palette.plate : Color.clear, in: RoundedRectangle(cornerRadius: 9))
        }
        .accessibilityLabel("\(lens.name) lens")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct OverlayMessage: View {
    let title: String
    let detail: String
    let actionTitle: String?
    let action: (() -> Void)?

    var body: some View {
        VStack(spacing: 10) {
            Text(title)
                .font(.system(.headline, weight: .semibold))
                .foregroundStyle(Palette.ink)
            Text(detail)
                .font(.system(.subheadline))
                .foregroundStyle(Palette.quiet)
                .multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .font(.system(.subheadline, weight: .medium))
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.rule, lineWidth: 1))
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.matte.opacity(0.85))
    }
}
