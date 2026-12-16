import XCTest
@testable import Lucent

final class SuggestionEngineTests: XCTestCase {

    /// Main lens f/1.78, daylight, no clipping, auto exposure, midday.
    private func scene(iso: Double = 50, shutter: Double = 1.0 / 1000, kelvin: Double = 5600,
                       bias: Double = 0, high: Double? = 0, low: Double? = 0, dark: Double? = 0.2,
                       hour: Int = 13, video: Bool = false, front: Bool = false,
                       manual: Bool = false, active: String? = nil) -> SceneSnapshot {
        SceneSnapshot(iso: iso, shutterSeconds: shutter, fNumber: 1.78, kelvin: kelvin, exposureBias: bias,
                      highlightsClipped: high, shadowsClipped: low, darkShare: dark, hour: hour,
                      isVideo: video, isFrontCamera: front, isManualExposure: manual, activeSceneID: active)
    }

    func testSceneEVMatchesKnownLight() {
        // f/1.78, 1/1000 s, ISO 50 ≈ EV 12.6 (bright overcast / open shade).
        XCTAssertEqual(scene().sceneEV, 12.63, accuracy: 0.05)
        // Compensation is added back: the scene is the same brightness.
        XCTAssertEqual(scene(bias: 1).sceneEV, 13.63, accuracy: 0.05)
    }

    func testOrdinaryDaylightNeedsNothing() {
        XCTAssertNil(SuggestionEngine.suggest(scene()))
    }

    func testDimLightSuggestsNight() {
        let s = SuggestionEngine.suggest(scene(iso: 3200, shutter: 1.0 / 15, kelvin: 3000))
        XCTAssertEqual(s?.action, .sceneProfile("builtin.night"))
        XCTAssertTrue(s?.reason.contains("indoors") ?? false)
    }

    func testDimLightInVideoSuggestsLowLightPreset() {
        let s = SuggestionEngine.suggest(scene(iso: 3200, shutter: 1.0 / 30, video: true))
        XCTAssertEqual(s?.action, .videoPreset("video.lowlight"))
    }

    func testNightTimeRaisesTheDimThreshold() {
        // About EV 5.25: fine at 2 pm, "dim" at 10 pm.
        let evening = scene(iso: 250, shutter: 1.0 / 30, hour: 22)
        let afternoon = scene(iso: 250, shutter: 1.0 / 30, hour: 14)
        XCTAssertEqual(evening.sceneEV, 5.25, accuracy: 0.1)
        XCTAssertEqual(SuggestionEngine.suggest(evening)?.id, "night")
        XCTAssertNil(SuggestionEngine.suggest(afternoon))
    }

    func testBacklitSubject() {
        let s = SuggestionEngine.suggest(scene(high: 0.05, dark: 0.45))
        XCTAssertEqual(s?.action, .sceneProfile("builtin.backlit-portrait"))
    }

    func testVeryBrightDaylightSuggestsSnowBeach() {
        let s = SuggestionEngine.suggest(scene(shutter: 1.0 / 8000, kelvin: 6200))
        XCTAssertEqual(s?.action, .sceneProfile("builtin.snow-beach"))
        // Not on the front camera (a face fills the frame there).
        XCTAssertNil(SuggestionEngine.suggest(scene(shutter: 1.0 / 8000, kelvin: 6200, front: true)))
    }

    func testClippedHighlightsStepDownButNeverBelowMinusTwo() {
        XCTAssertEqual(SuggestionEngine.suggest(scene(high: 0.06, dark: 0.1))?.action, .exposureBias(-0.7))
        let near = SuggestionEngine.suggest(scene(bias: -1.8, high: 0.06, dark: 0.1))
        guard case .exposureBias(let step)? = near?.action else { return XCTFail("expected an EV step") }
        XCTAssertEqual(step, -0.2, accuracy: 0.001)
        XCTAssertNil(SuggestionEngine.suggest(scene(bias: -2, high: 0.06, dark: 0.1)))
    }

    func testCrushedShadowsStepUp() {
        XCTAssertEqual(SuggestionEngine.suggest(scene(high: 0, low: 0.15))?.action, .exposureBias(0.7))
    }

    func testManualExposureGetsNoSuggestions() {
        XCTAssertNil(SuggestionEngine.suggest(scene(iso: 3200, shutter: 1.0 / 15, manual: true)))
    }

    func testAChosenSceneIsNotReplacedButExposureHelpStillComes() {
        XCTAssertNil(SuggestionEngine.suggest(scene(iso: 3200, shutter: 1.0 / 15, active: "builtin.action")))
        let s = SuggestionEngine.suggest(scene(high: 0.06, dark: 0.1, active: "builtin.action"))
        XCTAssertEqual(s?.id, "highlights")
    }

    func testHistogramShares() {
        // 64 bins, square-root scaled: equal bins mean equal counts.
        let shares = SceneSnapshot.shares(fromBins: Array(repeating: 1, count: 64))
        XCTAssertEqual(shares?.dark ?? 0, 0.25, accuracy: 0.0001)
        XCTAssertNil(SceneSnapshot.shares(fromBins: Array(repeating: 0, count: 64)))
    }

    func testFormat() {
        XCTAssertEqual(SuggestionEngine.format(0.7), "+0.7")
        XCTAssertEqual(SuggestionEngine.format(-0.7), "−0.7")
    }

    // MARK: - Tracker

    private let night = Suggestion(id: "night", title: "Night", reason: "", action: .sceneProfile("builtin.night"))

    func testSuggestionWaitsForTheSceneToSettle() {
        var tracker = SuggestionTracker()
        let start = Date()
        XCTAssertNil(tracker.update(night, now: start))
        XCTAssertNil(tracker.update(night, now: start.addingTimeInterval(0.6)))
        XCTAssertEqual(tracker.update(night, now: start.addingTimeInterval(1.3))?.id, "night")
    }

    func testSuggestionLingersBrieflyThenGoes() {
        var tracker = SuggestionTracker()
        let start = Date()
        _ = tracker.update(night, now: start)
        _ = tracker.update(night, now: start.addingTimeInterval(1.3))
        XCTAssertNotNil(tracker.update(nil, now: start.addingTimeInterval(1.5)))
        XCTAssertNotNil(tracker.update(nil, now: start.addingTimeInterval(2.5)))
        XCTAssertNil(tracker.update(nil, now: start.addingTimeInterval(3.1)))
    }

    func testDismissedSuggestionStaysQuietForTwoMinutes() {
        var tracker = SuggestionTracker()
        let start = Date()
        _ = tracker.update(night, now: start)
        _ = tracker.update(night, now: start.addingTimeInterval(1.3))
        tracker.dismiss("night", now: start.addingTimeInterval(2))
        XCTAssertNil(tracker.update(night, now: start.addingTimeInterval(10)))
        XCTAssertNil(tracker.update(night, now: start.addingTimeInterval(100)))
        _ = tracker.update(night, now: start.addingTimeInterval(125))
        XCTAssertEqual(tracker.update(night, now: start.addingTimeInterval(127))?.id, "night")
    }
}
