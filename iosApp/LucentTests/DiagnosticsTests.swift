import XCTest
@testable import Lucent

/// The log store, on a temporary folder (never the app's real logs).
final class DiagnosticsTests: XCTestCase {

    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    func testLineFormatKeepsOneEntryPerLine() {
        let line = LogStore.line(date: "2026-12-11T14:40:00.000+04:00", level: .error, category: .video,
                                 message: "first\nsecond")
        XCTAssertEqual(line, "2026-12-11T14:40:00.000+04:00 [ERROR] [video] first ⏎ second\n")
    }

    func testEntriesAreWrittenAndExported() throws {
        let store = LogStore(folder: folder)
        store.append(level: .info, category: .app, message: "hello")
        store.append(level: .warning, category: .camera, message: "interrupted")
        store.flush()
        let files = store.files()
        XCTAssertEqual(files.count, 1)
        let text = try String(contentsOf: files[0], encoding: .utf8)
        XCTAssertTrue(text.contains("[INFO] [app] hello"))
        XCTAssertTrue(text.contains("[WARN] [camera] interrupted"))
        let export = try XCTUnwrap(store.exportBundle())
        XCTAssertTrue(try String(contentsOf: export, encoding: .utf8).contains("interrupted"))
    }

    func testANewFileStartsWhenTheCurrentOneIsFull() {
        let store = LogStore(folder: folder, maxFileBytes: 200)
        for index in 0..<20 { store.append(level: .info, category: .app, message: "entry \(index) padding padding") }
        store.flush()
        XCTAssertGreaterThan(store.files().count, 1)
    }

    func testOldFilesAreRemovedButTheSessionMarkerIsKept() throws {
        let store = LogStore(folder: folder, retentionDays: 14)
        store.append(level: .info, category: .app, message: "today")
        store.flush()
        let old = folder.appendingPathComponent("Lucent-2026-01-01.log")
        try "old".write(to: old, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -20 * 86_400)],
                                              ofItemAtPath: old.path)
        store.markActive(true)
        store.removeOldFiles()
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(store.previousSessionWasActive())
        XCTAssertEqual(store.files().count, 1)
    }

    func testUncleanExitMarker() {
        let store = LogStore(folder: folder)
        XCTAssertFalse(store.previousSessionWasActive())
        store.markActive(true)
        XCTAssertTrue(store.previousSessionWasActive())
        store.markActive(false)
        XCTAssertFalse(store.previousSessionWasActive())
    }

    func testClearingKeepsNothingButTheMarker() {
        let store = LogStore(folder: folder)
        store.append(level: .error, category: .crash, message: "x")
        store.markActive(true)
        store.removeAll()
        XCTAssertTrue(store.files().isEmpty)
        XCTAssertTrue(store.previousSessionWasActive())
    }
}
