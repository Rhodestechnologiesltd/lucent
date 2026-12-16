@preconcurrency import AVFoundation
import Foundation
import os
import Shared

/// Photo or video. Each mode configures the session differently; switching resets the lens to
/// automatic, like changing lenses. The photo path is restored exactly when you return.
enum CaptureMode: String, Sendable, CaseIterable, Codable {
    case photo, video
}

enum VideoResolution: String, Sendable, CaseIterable, Codable {
    case hd1080, uhd4K

    /// Landscape sensor dimensions, as the camera formats describe them.
    var width: Int32 { self == .uhd4K ? 3840 : 1920 }
    var height: Int32 { self == .uhd4K ? 2160 : 1080 }
    var label: String { self == .uhd4K ? "4K" : "1080p" }

    init(height: Int32) { self = height >= 2160 ? .uhd4K : .hd1080 }
}

/// Raw values match the shared rules ("off", "standard", "cinematic").
enum StabilizationChoice: String, Sendable, CaseIterable, Codable {
    case off, standard, cinematic

    var mode: AVCaptureVideoStabilizationMode {
        switch self {
        case .off: return .off
        case .standard: return .standard
        case .cinematic: return .cinematic
        }
    }

    var label: String {
        switch self {
        case .off: return "Off"
        case .standard: return "Standard"
        case .cinematic: return "Cinematic"
        }
    }
}

/// Raw values match the shared rules ("hevc", "h264", "prores").
enum VideoCodecChoice: String, Sendable, CaseIterable, Codable {
    case hevc, h264, prores

    var codec: AVVideoCodecType {
        switch self {
        case .hevc: return .hevc
        case .h264: return .h264
        case .prores: return .proRes422HQ
        }
    }

    var label: String {
        switch self {
        case .hevc: return "HEVC"
        case .h264: return "H.264"
        case .prores: return "ProRes 422 HQ"
        }
    }
}

/// Raw values match the shared rules ("sdr", "hlg", "log").
enum DynamicRange: String, Sendable, CaseIterable, Codable {
    case sdr, hlg, log

    var label: String {
        switch self {
        case .sdr: return "SDR"
        case .hlg: return "HDR (HLG)"
        case .log: return "Apple Log"
        }
    }

    /// The colour space the camera records in for this range.
    var colorSpace: AVCaptureColorSpace {
        switch self {
        case .sdr: return .sRGB
        case .hlg: return .HLG_BT2020
        case .log: return .appleLog
        }
    }

    /// SDR uses 8-bit formats; HDR and Log need the camera's 10-bit formats.
    var isTenBit: Bool { self != .sdr }
}

/// What the person chose for video. Remembered across launches.
struct VideoSettings: Sendable, Equatable, Codable {
    var resolution: VideoResolution = .uhd4K
    var fps: Int = 30
    var stabilization: StabilizationChoice = .standard
    var codec: VideoCodecChoice = .hevc
    var range: DynamicRange = .sdr

    /// Short form for the top bar, e.g. "4K·30" or "4K·30·HDR".
    var summary: String {
        switch range {
        case .sdr: return "\(resolution.label)·\(fps)"
        case .hlg: return "\(resolution.label)·\(fps)·HDR"
        case .log: return "\(resolution.label)·\(fps)·LOG"
        }
    }

    private enum CodingKeys: String, CodingKey { case resolution, fps, stabilization, codec, range }

    /// Settings saved by earlier versions (without `range`) still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        resolution = try c.decodeIfPresent(VideoResolution.self, forKey: .resolution) ?? .uhd4K
        fps = try c.decodeIfPresent(Int.self, forKey: .fps) ?? 30
        stabilization = try c.decodeIfPresent(StabilizationChoice.self, forKey: .stabilization) ?? .standard
        codec = try c.decodeIfPresent(VideoCodecChoice.self, forKey: .codec) ?? .hevc
        range = try c.decodeIfPresent(DynamicRange.self, forKey: .range) ?? .sdr
    }

    var estimatedMBPerMinute: Double {
        VideoRules.shared.estimatedMegabytesPerMinute(height: resolution.height, fps: Int32(fps), codec: codec.rawValue)
    }

    var choice: VideoChoice {
        VideoChoice(height: resolution.height, fps: Int32(fps), stabilization: stabilization.rawValue,
                    codec: codec.rawValue, range: range.rawValue)
    }

    init() {}

    init(_ choice: VideoChoice) {
        resolution = VideoResolution(height: choice.height)
        fps = Int(choice.fps)
        stabilization = StabilizationChoice(rawValue: choice.stabilization) ?? .off
        codec = VideoCodecChoice(rawValue: choice.codec) ?? .h264
        range = DynamicRange(rawValue: choice.range) ?? .sdr
    }

    /// Candidate frame rates; each lens offers a subset.
    static let frameRates = [24, 25, 30, 50, 60, 120]
}

/// A setting Lucent could not honour, with what it used instead and why.
struct VideoNote: Sendable, Equatable, Identifiable {
    var setting: String
    var requested: String
    var applied: String
    var reason: String
    var id: String { setting }

    var sentence: String { "\(setting): \(applied) instead of \(requested). \(reason)" }
}

/// One size and frame rate the lens records, with the dynamic ranges it offers there.
struct VideoModeOption: Sendable, Equatable {
    var resolution: VideoResolution
    var fps: Int
    var ranges: [DynamicRange]
}

/// What the current lens can record.
struct VideoOptions: Sendable, Equatable {
    var modes: [VideoModeOption]
    /// For the lens's current format.
    var stabilization: [StabilizationChoice]
    /// For the lens's current format (ProRes appears only where iOS offers it).
    var codecs: [VideoCodecChoice]

    var resolutions: [VideoResolution] {
        VideoResolution.allCases.filter { resolution in modes.contains { $0.resolution == resolution } }
    }

    /// Frame rates available at each resolution.
    var frameRates: [VideoResolution: [Int]] {
        Dictionary(grouping: modes, by: \.resolution).mapValues { $0.map(\.fps).sorted() }
    }

    func ranges(_ resolution: VideoResolution, _ fps: Int) -> [DynamicRange] {
        modes.first { $0.resolution == resolution && $0.fps == fps }?.ranges ?? [.sdr]
    }

    /// The same capabilities in the shared rules' terms.
    var capabilities: VideoCapabilities {
        VideoCapabilities(
            modes: modes.map {
                VideoMode(height: $0.resolution.height, fps: Int32($0.fps), ranges: $0.ranges.map(\.rawValue))
            },
            stabilization: stabilization.map(\.rawValue),
            codecs: codecs.map(\.rawValue))
    }
}

/// The video setup a lens ended up with: what was applied, what else it offers, and any
/// requested settings that had to change (never silently).
struct VideoSetup: Sendable, Equatable {
    var applied: VideoSettings
    var options: VideoOptions
    var notes: [VideoNote]
    /// False with ProRes: iOS cannot run the live-frame tools (peaking, histogram, false
    /// colour, look preview) alongside a ProRes recording.
    var monitoring: Bool
}

enum VideoLog {
    /// Diagnostics for capture problems. File paths and anything personal are kept private.
    static let logger = Logger(subsystem: "app.lucent", category: "video")
}

/// Reports recording start and finish from the movie output.
final class MovieRecordingDelegate: NSObject, AVCaptureFileOutputRecordingDelegate, @unchecked Sendable {
    private let onStart: @Sendable () -> Void
    private let onFinish: @Sendable (URL?, String?) -> Void

    init(onStart: @escaping @Sendable () -> Void, onFinish: @escaping @Sendable (URL?, String?) -> Void) {
        self.onStart = onStart
        self.onFinish = onFinish
    }

    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL,
                    from connections: [AVCaptureConnection]) {
        AppLog.info("recording started", .video)
        onStart()
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection], error: Error?) {
        guard let error else {
            AppLog.info("recording finished normally", .video)
            return onFinish(outputFileURL, nil)
        }
        let nsError = error as NSError
        // Recording can end early (a call, low storage, the phone too hot) yet still produce a
        // usable file. Apple marks that case; keep the file then.
        let usable = nsError.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? false
        AppLog.error("recording ended early: domain=\(nsError.domain) code=\(nsError.code) usable=\(usable)", .video)
        if usable {
            onFinish(outputFileURL, nil)
        } else {
            try? FileManager.default.removeItem(at: outputFileURL)
            onFinish(nil, error.localizedDescription)
        }
    }
}
