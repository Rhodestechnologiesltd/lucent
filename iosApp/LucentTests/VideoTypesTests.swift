import Shared
import XCTest
@testable import Lucent

/// Logic-only tests: no camera needed, so they run on the iOS Simulator.
/// Hardware behaviour (recording, stabilisation, audio) can only be checked on a phone.
@MainActor
final class VideoTypesTests: XCTestCase {

    func testSettingsRoundTripThroughTheSharedRules() {
        var settings = VideoSettings()
        settings.resolution = .hd1080
        settings.fps = 60
        settings.stabilization = .cinematic
        settings.codec = .h264
        XCTAssertEqual(VideoSettings(settings.choice), settings)
    }

    func testUnknownStringsFromTheSharedRulesFallBackSafely() {
        let odd = VideoChoice(height: 720, fps: 30, stabilization: "magic", codec: "prores")
        let settings = VideoSettings(odd)
        XCTAssertEqual(settings.resolution, .hd1080)
        XCTAssertEqual(settings.stabilization, .off)
        XCTAssertEqual(settings.codec, .h264)
    }

    func testSettingsSavedBeforeHDRStillLoad() throws {
        // What version 0.9.2 saved: no "range" key.
        let old = #"{"resolution":"hd1080","fps":24,"stabilization":"cinematic","codec":"hevc"}"#
        let settings = try JSONDecoder().decode(VideoSettings.self, from: Data(old.utf8))
        XCTAssertEqual(settings.fps, 24)
        XCTAssertEqual(settings.stabilization, .cinematic)
        XCTAssertEqual(settings.range, .sdr)
    }

    func testRangeAndProResMapping() {
        var settings = VideoSettings()
        settings.range = .log
        settings.codec = .prores
        XCTAssertEqual(VideoSettings(settings.choice), settings)
        XCTAssertEqual(settings.summary, "4K·30·LOG")
        XCTAssertEqual(VideoCodecChoice.prores.codec, .proRes422HQ)
        XCTAssertEqual(DynamicRange.hlg.colorSpace, .HLG_BT2020)
        XCTAssertFalse(DynamicRange.sdr.isTenBit)
    }

    func testLogNeedsProResThroughTheSharedRules() {
        let options = VideoOptions(modes: [VideoModeOption(resolution: .uhd4K, fps: 30, ranges: [.sdr, .log])],
                                   stabilization: [.off], codecs: [.hevc, .h264])
        var wanted = VideoSettings()
        wanted.stabilization = .off
        wanted.range = .log
        let result = VideoRules.shared.resolve(requested: wanted.choice, caps: options.capabilities)
        XCTAssertEqual(VideoSettings(result.applied).range, .sdr)
        XCTAssertEqual(result.adjustments.count, 1)
    }

    func testModelNames() {
        XCTAssertEqual(DeviceName.name(for: "iPhone18,1"), "iPhone 17 Pro")
        XCTAssertEqual(DeviceName.name(for: "iPhone18,4"), "iPhone Air")
        XCTAssertEqual(DeviceName.name(for: "iPhone13,2"), "iPhone 12")
        XCTAssertEqual(DeviceName.name(for: "iPhone99,9"), "iPhone")
    }

    func testSavedSettingsDecode() throws {
        var settings = VideoSettings()
        settings.fps = 24
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(VideoSettings.self, from: data), settings)
    }

    func testCapabilitiesListOnlyWhatTheLensOffers() {
        let options = VideoOptions(
            modes: [VideoModeOption(resolution: .uhd4K, fps: 24, ranges: [.sdr]),
                    VideoModeOption(resolution: .uhd4K, fps: 30, ranges: [.sdr, .hlg])],
            stabilization: [.off, .standard],
            codecs: [.hevc])
        XCTAssertEqual(options.resolutions, [.uhd4K])
        XCTAssertEqual(options.frameRates[.uhd4K], [24, 30])
        XCTAssertEqual(options.ranges(.uhd4K, 30), [.sdr, .hlg])
        XCTAssertEqual(options.ranges(.hd1080, 30), [.sdr])
        let caps = options.capabilities
        XCTAssertEqual(Set(caps.modes.map { "\($0.height)@\($0.fps)" }), ["2160@24", "2160@30"])
        XCTAssertEqual(caps.modes.first { $0.fps == 30 }?.ranges, ["sdr", "hlg"])
        XCTAssertEqual(caps.stabilization, ["off", "standard"])
        XCTAssertEqual(caps.codecs, ["hevc"])
    }

    func testUnsupportedRequestIsChangedWithAReason() {
        let options = VideoOptions(modes: [VideoModeOption(resolution: .hd1080, fps: 30, ranges: [.sdr])],
                                   stabilization: [.off], codecs: [.h264])
        var wanted = VideoSettings()   // 4K 30, standard, HEVC
        wanted.fps = 30
        let result = VideoRules.shared.resolve(requested: wanted.choice, caps: options.capabilities)
        let applied = VideoSettings(result.applied)
        XCTAssertEqual(applied.resolution, .hd1080)
        XCTAssertEqual(applied.stabilization, .off)
        XCTAssertEqual(applied.codec, .h264)
        XCTAssertEqual(result.adjustments.count, 3)
        XCTAssertTrue(result.adjustments.allSatisfy { !$0.reason.isEmpty })
    }

    func testFalseColourBands() {
        XCTAssertEqual(FalseColorScale.color(for: 1.0).0, 1.0)            // clipped = red
        XCTAssertEqual(FalseColorScale.color(for: 1.0).1, 0.15, accuracy: 1e-9)
        XCTAssertEqual(FalseColorScale.color(for: 0.42).1, 0.8, accuracy: 1e-9) // mid-grey = green
        let grey = FalseColorScale.color(for: 0.25)
        XCTAssertEqual(grey.0, 0.25, accuracy: 1e-9)                       // outside bands = grey
        XCTAssertEqual(grey.0, grey.2, accuracy: 1e-9)
        XCTAssertEqual(FalseColorScale.rampImage().extent.size, CGSize(width: 256, height: 1))
    }

    func testDurationFormatting() {
        XCTAssertEqual(CameraModel.duration(0), "00:00")
        XCTAssertEqual(CameraModel.duration(21.4), "00:21")
        XCTAssertEqual(CameraModel.duration(3725), "1:02:05")
        XCTAssertEqual(CameraModel.duration(-5), "00:00")
    }

    func testVideoNoteSentenceNamesBothValues() {
        let note = VideoNote(setting: "Frame rate", requested: "120 fps", applied: "60 fps", reason: "Not at 4K.")
        XCTAssertEqual(note.sentence, "Frame rate: 60 fps instead of 120 fps. Not at 4K.")
    }

    func testDeviceNameFallsBackToIPhone() {
        // The simulator reports a Mac architecture, not an iPhone model.
        XCTAssertFalse(DeviceName.marketingName.isEmpty)
    }
}
