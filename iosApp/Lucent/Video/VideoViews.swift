import AVKit
import Shared
import SwiftUI

/// Video settings: preset, resolution, frame rate, stabilisation, codec and shutter display.
/// Only what the current lens can record is offered; anything Lucent had to change is listed.
struct VideoSettingsView: View {
    let model: CameraModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: VideoSettings

    init(model: CameraModel) {
        self.model = model
        _draft = State(initialValue: model.videoSetup?.applied ?? model.videoSettings)
    }

    private var options: VideoOptions? { model.videoSetup?.options }

    var body: some View {
        NavigationStack {
            Form {
                if let notes = model.videoSetup?.notes, !notes.isEmpty {
                    Section("Changed to fit this lens") {
                        ForEach(notes) { note in
                            Text(note.sentence).font(.footnote)
                        }
                    }
                }

                Section {
                    presetRow(id: nil, name: "None", guidance: "Everything automatic, or exactly as you set it.")
                    ForEach(VideoPresets.shared.all, id: \.presetId) { preset in
                        presetRow(id: preset.presetId, name: preset.name, guidance: preset.guidance)
                    }
                } header: {
                    Text("Scene")
                } footer: {
                    Text("Scenes set only what they describe, using what this lens supports. Anything you change by hand afterwards stays yours.")
                }

                if let options {
                    Section("Recording") {
                        Picker("Resolution", selection: $draft.resolution) {
                            ForEach(options.resolutions, id: \.self) { Text($0.label).tag($0) }
                        }
                        Picker("Frame rate", selection: $draft.fps) {
                            ForEach(options.frameRates[draft.resolution] ?? [], id: \.self) { Text("\($0) fps").tag($0) }
                        }
                        Picker("Dynamic range", selection: $draft.range) {
                            ForEach(DynamicRange.allCases, id: \.self) { range in
                                Text(rangeLabel(range, options: options)).tag(range)
                            }
                        }
                        Picker("Stabilisation", selection: $draft.stabilization) {
                            ForEach(StabilizationChoice.allCases, id: \.self) { choice in
                                Text(stabilizationLabel(choice, options: options)).tag(choice)
                            }
                        }
                        Picker("Codec", selection: $draft.codec) {
                            ForEach(VideoCodecChoice.allCases, id: \.self) { codec in
                                Text(codecLabel(codec, options: options)).tag(codec)
                            }
                        }
                    }
                } else {
                    Section {
                        Text("Switch to VIDEO to see what this lens can record.").font(.footnote)
                    }
                }

                if draft.range != .sdr || draft.codec == .prores {
                    Section("About this format") {
                        if draft.range == .hlg {
                            Text("HDR (HLG) records 10-bit video with brighter highlights. It looks its best on HDR screens; on others it is shown toned down.").font(.footnote)
                        }
                        if draft.range == .log {
                            Text("Apple Log keeps the widest range for colour grading and looks flat until graded, in the viewfinder too. It is recorded with ProRes, so Lensora's look preview is off; apply a Log-to-Rec. 709 LUT when editing (Apple publishes one for Apple Log).").font(.footnote)
                        }
                        if draft.codec == .prores {
                            Text("ProRes files are very large (about 6 GB per minute in 4K). While ProRes is selected, peaking, histogram, false colour and look preview are off: iOS cannot run them alongside a ProRes recording. Some combinations, such as 4K 60 fps, may need recording to an external drive, which Lensora does not support yet; iOS then reports the problem when recording starts.").font(.footnote)
                        }
                    }
                }

                Section {
                    Toggle("Show shutter as angle", isOn: Binding(
                        get: { model.showShutterAngle }, set: { model.showShutterAngle = $0 }))
                } footer: {
                    Text("180° means the shutter is open for half of each frame (1/48 s at 24 fps, 1/60 s at 30 fps): the motion blur audiences are used to. The shutter can never be longer than one frame.")
                }

                Section {
                    LabeledContent("File size", value: "about \(Int(draft.estimatedMBPerMinute.rounded())) MB per minute")
                    if let minutes = model.minutesLeft {
                        LabeledContent("Space for", value: "about \(minutes) min")
                    }
                    LabeledContent("Microphone", value: model.hasMicrophone ? "On" : "Off (silent video)")
                } footer: {
                    Text("Estimates from Apple's published figures. Only formats this lens reports are recorded; anything else is changed with a note explaining why.")
                }
            }
            .navigationTitle("Video")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Apply") {
                        let settings = draft
                        Task { await model.applyVideoSettings(settings) }
                        dismiss()
                    }
                    .disabled(options == nil || model.isRecordingBusy)
                }
            }
            .onChange(of: draft.resolution) { _, resolution in
                // Keep the frame rate valid for the new resolution (shown, not silent).
                let rates = options?.frameRates[resolution] ?? []
                if !rates.contains(draft.fps), let nearest = rates.min(by: { abs($0 - draft.fps) < abs($1 - draft.fps) }) {
                    draft.fps = nearest
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func presetRow(id: String?, name: String, guidance: String) -> some View {
        let isActive = model.activeVideoPresetID == id
        return Button {
            Task { await model.chooseVideoPreset(id) }
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(name).foregroundStyle(Palette.ink)
                    if isActive { Image(systemName: "checkmark").foregroundStyle(Palette.ink) }
                }
                Text(guidance).font(.caption).foregroundStyle(Palette.quiet)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.isRecordingBusy)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private func rangeLabel(_ range: DynamicRange, options: VideoOptions) -> String {
        let pro = range == .log && !SubscriptionManager.shared.isPro ? " · Pro" : ""
        return options.ranges(draft.resolution, draft.fps).contains(range)
            ? range.label + pro : "\(range.label)\(pro) (not at \(draft.resolution.label) \(draft.fps) fps)"
    }

    private func codecLabel(_ codec: VideoCodecChoice, options: VideoOptions) -> String {
        // Codec availability is reported for the current format; Apply rechecks it for the new one.
        let pro = codec == .prores && !SubscriptionManager.shared.isPro ? " · Pro" : ""
        return options.codecs.contains(codec) || codec == .prores && model.videoSetup?.applied.codec == .prores
            ? codec.label + pro : "\(codec.label)\(pro) (not at current setting)"
    }

    private func stabilizationLabel(_ choice: StabilizationChoice, options: VideoOptions) -> String {
        // Availability is for the lens's current format; Apply checks the new one and reports changes.
        options.stabilization.contains(choice) ? choice.label : "\(choice.label) (not at current setting)"
    }
}

/// Plays the most recent recording. A copy is already in Photos.
struct ClipPlayerView: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?

    var body: some View {
        NavigationStack {
            VideoPlayer(player: player)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Last clip")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
                }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            let player = AVPlayer(url: url)
            self.player = player
            player.play()
        }
        .onDisappear { player?.pause() }
    }
}

/// Microphone level, -60 to 0 dBFS. Amber from -6 (risk of distortion); red is kept for recording.
struct AudioMeterView: View {
    let level: Double?
    let hasMicrophone: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: hasMicrophone ? "mic.fill" : "mic.slash.fill")
                .font(.system(size: 11))
                .foregroundStyle(hasMicrophone ? Palette.ink : Palette.warning)
            if hasMicrophone {
                GeometryReader { geometry in
                    let fraction = max(0, min(1, ((level ?? -60) + 60) / 60))
                    ZStack(alignment: .leading) {
                        Capsule().fill(Palette.rule)
                        Capsule().fill(color).frame(width: geometry.size.width * fraction)
                    }
                }
                .frame(width: 90, height: 5)
            } else {
                Text("NO SOUND")
                    .font(.system(.caption2, weight: .semibold))
                    .foregroundStyle(Palette.warning)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Palette.scrim, in: RoundedRectangle(cornerRadius: 8))
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel("Microphone")
        .accessibilityValue(hasMicrophone ? levelDescription : "Off, video is silent")
    }

    private var color: Color {
        guard let level else { return Palette.quiet }
        // Near clipping is a warning; red stays reserved for recording.
        if level > -6 { return Palette.warning }
        return Palette.ink
    }

    private var levelDescription: String {
        guard let level else { return "No signal" }
        return "\(Int(level.rounded())) decibels"
    }
}

/// Red dot, running time and space left, at the top of the viewfinder while recording.
struct RecordingIndicator: View {
    let startedAt: Date?
    let phase: RecordingPhase
    let minutesLeft: Int?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            HStack(spacing: 6) {
                Circle().fill(Palette.record).frame(width: 8, height: 8)
                    .opacity(phase == .recording && Int(context.date.timeIntervalSince1970 * 2) % 2 == 0 ? 0.35 : 1)
                Text(label(now: context.date))
                    .font(LucentFont.timecode)
                    .foregroundStyle(Palette.ink)
                if let left = remaining(now: context.date), phase == .recording {
                    Text("· \(left) min left")
                        .font(.system(.caption2).monospacedDigit())
                        .foregroundStyle(left < 3 ? Palette.warning : Palette.quiet)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Palette.scrim, in: Capsule())
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Recording")
    }

    /// Space left counts down as the file grows (estimated at the start of the recording).
    private func remaining(now: Date) -> Int? {
        guard let minutesLeft else { return nil }
        let elapsed = startedAt.map { Int(now.timeIntervalSince($0) / 60) } ?? 0
        return max(0, minutesLeft - elapsed)
    }

    private func label(now: Date) -> String {
        switch phase {
        case .starting: return "STARTING"
        case .stopping: return "STOPPING"
        case .saving: return "SAVING"
        default: return CameraModel.duration(startedAt.map { now.timeIntervalSince($0) } ?? 0)
        }
    }
}
