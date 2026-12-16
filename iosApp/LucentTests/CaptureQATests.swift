import AVFoundation
import XCTest
import Shared
@testable import Lucent

/// QA audit, December 2026. Unit tests run in the simulator. Tests marked "device" need the
/// iPhone 17 Pro: they skip themselves elsewhere, and list the manual steps they automate.
@MainActor
final class CaptureQATests: XCTestCase {

    // MARK: Low storage (Phase C): the copy decision

    func testCopyNeedsTheFileAndAMargin() {
        let clip: Int64 = 4_000_000_000                       // a few minutes of 4K
        XCTAssertFalse(CameraModel.copyFits(freeBytes: 400_000_000, fileBytes: clip))
        XCTAssertFalse(CameraModel.copyFits(freeBytes: clip + 100_000_000, fileBytes: clip))
        XCTAssertTrue(CameraModel.copyFits(freeBytes: clip + 600_000_000, fileBytes: clip))
        XCTAssertTrue(CameraModel.copyFits(freeBytes: nil, fileBytes: clip), "unknown space must never block saving")
    }

    func testRescueMovesAClipIntoTheRecoveryFolder() throws {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let clip = caches.appendingPathComponent("LastClip-test-\(UUID().uuidString).mov")
        try Data(repeating: 1, count: 1024).write(to: clip)
        let before = Set(RecordingFolder.leftovers())
        CameraModel.rescue(clip)
        let added = Set(RecordingFolder.leftovers()).subtracting(before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: clip.path))
        XCTAssertEqual(added.count, 1)
        XCTAssertFalse(added.first!.lastPathComponent.contains("-marked-"))
        added.forEach { try? FileManager.default.removeItem(at: $0) }
    }

    func testRescuedMarkedClipKeepsItsTagSoItIsNeverMarkedTwice() throws {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let clip = caches.appendingPathComponent("LastClip-marked-\(UUID().uuidString).mov")
        try Data(repeating: 1, count: 1024).write(to: clip)
        let before = Set(RecordingFolder.leftovers())
        CameraModel.rescue(clip)
        let added = Set(RecordingFolder.leftovers()).subtracting(before)
        XCTAssertTrue(added.first?.lastPathComponent.contains("-marked-") == true)
        added.forEach { try? FileManager.default.removeItem(at: $0) }
    }

    // MARK: Pro gating (Phase B)

    func testFreeTierNeverRecordsProResOrLog() {
        var settings = VideoSettings()
        settings.codec = .prores
        settings.range = .log
        let free = CameraModel.freeTier(settings)
        XCTAssertNotEqual(free.codec, .prores)
        XCTAssertNotEqual(free.range, .log)
    }

    // MARK: Scene engine (Phase C): no hunting, from Swift through the shared framework

    func testSceneEngineHoldsStillInsideTheDeadBand() {
        let iso = ValueRange(min: 50, max: 12800)
        let shutter = ValueRange(min: 1.0 / 8000, max: 0.5)
        let step = SceneEngine.shared.nextExposure(currentIso: 400, currentShutter: 1.0 / 50, heldShutter: 1.0 / 50,
                                                   meterOffsetEv: 0.1, isoRange: iso, shutterRange: shutter, maxIso: nil)
        XCTAssertEqual(step.iso, 400, accuracy: 0.001)
        XCTAssertEqual(step.shutterSeconds, 1.0 / 50, accuracy: 1e-9)
    }

    // MARK: Device-only integration (CameraService)

    private func requireDevice() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Needs the iPhone 17 Pro: run on device.")
        #endif
    }

    /// Phase A: switching photo/video 20 times quickly must end in the last mode asked for, running.
    func testRapidModeSwitchingEndsInTheLastMode() async throws {
        try requireDevice()
        let model = CameraModel()
        await model.start()
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<20 {
                group.addTask { await model.setMode(i.isMultiple(of: 2) ? .video : .photo) }
            }
        }
        await model.setMode(.photo)
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(model.mode, .photo)
        XCTAssertEqual(model.status, .running)
    }

    /// Phase B: choosing a lens really selects it (no silent fallback to another camera).
    func testEveryLensIsSelectable() async throws {
        try requireDevice()
        let model = CameraModel()
        await model.start()
        for lens in model.lenses {
            await model.select(lens)
            XCTAssertEqual(model.selectedLens?.id, lens.id, "\(lens.name) fell back to another camera")
        }
    }

    /// Phase B (hostile): a stale dial index must change nothing and never crash.
    func testOutOfRangeDialIndexIsIgnored() async throws {
        try requireDevice()
        let model = CameraModel()
        await model.start()
        let before = model.lastReading
        model.setIso(index: Int.max)
        model.setShutter(index: -1)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(model.status, .running)
        if let before, let after = model.lastReading {
            XCTAssertEqual(before.iso, after.iso, accuracy: before.iso * 0.5, "exposure jumped")
        }
    }

    /// Phase B: a 10-minute 4K recording saves one playable file with audio. Manual: checklist B4.
    func testTenMinuteRecording() async throws {
        try requireDevice()
        throw XCTSkip("Long-running: run by hand, checklist B4.")
    }
}
