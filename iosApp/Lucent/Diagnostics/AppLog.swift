import Foundation
import os
import UIKit

/// Lucent's diagnostic log, kept on this iPhone only.
///
/// What is written: app and iOS versions, phone model, camera and mode changes, settings applied
/// (and any Lucent had to change), recordings started and finished, errors, heat, interruptions,
/// and crashes. What is never written: photos, video, sound, location, file names from Photos,
/// or anything typed. Nothing is sent anywhere; the log leaves the phone only if you share it.
///
/// Files: Application Support/Logs/Lucent-YYYY-MM-DD.log, a new file per day (and per 5 MB),
/// kept for 14 days. Also mirrored to the Xcode console through the system logger.
enum AppLog {

    enum Category: String, Sendable {
        case app, camera, photo, video, ui, crash
    }

    enum Level: String, Sendable {
        case debug = "DEBUG", info = "INFO", warning = "WARN", error = "ERROR"
    }

    static func debug(_ message: @autoclosure () -> String, _ category: Category = .app) {
        guard LogStore.shared.detailed else { return }
        write(.debug, category, message())
    }

    static func info(_ message: @autoclosure () -> String, _ category: Category = .app) {
        write(.info, category, message())
    }

    static func warning(_ message: @autoclosure () -> String, _ category: Category = .app) {
        write(.warning, category, message())
    }

    static func error(_ message: @autoclosure () -> String, _ category: Category = .app) {
        write(.error, category, message())
    }

    private static func write(_ level: Level, _ category: Category, _ message: String) {
        let logger = Logger(subsystem: "app.lucent", category: category.rawValue)
        switch level {
        case .debug: logger.debug("\(message)")
        case .info: logger.info("\(message)")
        case .warning: logger.warning("\(message)")
        case .error: logger.error("\(message)")
        }
        LogStore.shared.append(level: level, category: category, message: message)
    }

    // MARK: - Session

    /// Called once at launch: writes a header describing this phone and app, and notes if the
    /// previous session ended without going to the background first (a crash, or iOS closing it).
    @MainActor
    static func startSession() {
        let store = LogStore.shared
        // Checked before anything else touches the folder.
        let endedUnexpectedly = store.previousSessionWasActive()
        store.removeOldFiles()
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        info("──────── Lensora \(version) (\(build)) started ────────")
        info("Device: \(DeviceName.marketingName) [\(DeviceName.identifier)], iOS \(UIDevice.current.systemVersion)")
        info("Free storage: \(freeStorageDescription()), low power mode: \(ProcessInfo.processInfo.isLowPowerModeEnabled ? "on" : "off"), thermal: \(thermalDescription())")
        if endedUnexpectedly {
            warning("The previous session ended while Lensora was open (a crash, or iOS closed the app). See any crash entries above or in the crash reports.", .crash)
        }
        store.markActive(true)
    }

    /// The app went to the background (a clean point) or came back.
    static func setForeground(_ foreground: Bool) {
        info(foreground ? "App in foreground" : "App in background")
        LogStore.shared.markActive(foreground)
    }

    static func freeStorageDescription() -> String {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        guard let bytes = (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage else { return "unknown" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func thermalDescription() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "normal"
        case .fair: return "warm"
        case .serious: return "hot"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }
}

/// Writes log lines to disk on its own queue, so logging never blocks the camera or the UI.
final class LogStore: @unchecked Sendable {

    static let shared = LogStore(folder: LogStore.defaultFolder)

    static let defaultFolder: URL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Logs", isDirectory: true)

    let folder: URL
    /// Days of logs kept.
    let retentionDays: Int
    /// A new file is started beyond this size.
    let maxFileBytes: Int

    private let queue = DispatchQueue(label: "app.lucent.log", qos: .utility)
    private let formatter: ISO8601DateFormatter
    private let dayFormatter: DateFormatter
    private var handle: FileHandle?
    private var currentFile: URL?
    private let detailedLock = OSAllocatedUnfairLock(initialState: UserDefaults.standard.bool(forKey: "lucent.log.detailed"))

    /// More frequent entries (each setting change). Off by default to keep logs small.
    var detailed: Bool {
        get { detailedLock.withLock { $0 } }
        set {
            detailedLock.withLock { $0 = newValue }
            UserDefaults.standard.set(newValue, forKey: "lucent.log.detailed")
        }
    }

    init(folder: URL, retentionDays: Int = 14, maxFileBytes: Int = 5_000_000) {
        self.folder = folder
        self.retentionDays = retentionDays
        self.maxFileBytes = maxFileBytes
        formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = .current
        dayFormatter = DateFormatter()
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.dateFormat = "yyyy-MM-dd"
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var excluded = folder
        try? excluded.setResourceValues(values)
    }

    static func line(date: String, level: AppLog.Level, category: AppLog.Category, message: String) -> String {
        // One entry per line, so the file reads and searches easily.
        let flat = message.replacingOccurrences(of: "\n", with: " ⏎ ")
        return "\(date) [\(level.rawValue)] [\(category.rawValue)] \(flat)\n"
    }

    func append(level: AppLog.Level, category: AppLog.Category, message: String, date: Date = Date()) {
        queue.async { [self] in
            let text = Self.line(date: formatter.string(from: date), level: level, category: category, message: message)
            guard let data = text.data(using: .utf8), let handle = handleForWriting(date: date) else { return }
            handle.write(data)
        }
    }

    /// Waits until everything queued so far is on disk (used before sharing and in tests).
    func flush() {
        queue.sync { try? handle?.synchronize() }
    }

    private func handleForWriting(date: Date) -> FileHandle? {
        let day = dayFormatter.string(from: date)
        if let currentFile, let handle, currentFile.lastPathComponent.hasPrefix("Lucent-\(day)"),
           (try? handle.offset()) ?? 0 < UInt64(maxFileBytes) {
            return handle
        }
        try? handle?.close()
        handle = nil
        var index = 1
        var file = folder.appendingPathComponent("Lucent-\(day).log")
        while let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int,
              size >= maxFileBytes {
            index += 1
            file = folder.appendingPathComponent("Lucent-\(day)-\(index).log")
        }
        if !FileManager.default.fileExists(atPath: file.path) {
            FileManager.default.createFile(atPath: file.path, contents: nil)
        }
        guard let opened = try? FileHandle(forWritingTo: file) else { return nil }
        _ = try? opened.seekToEnd()
        handle = opened
        currentFile = file
        return opened
    }

    /// Log files and crash reports, newest first.
    func files() -> [URL] {
        flush()
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return urls.filter { ["log", "json", "txt"].contains($0.pathExtension) }
            .sorted { modified($0) > modified($1) }
    }

    func removeOldFiles(now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-Double(retentionDays) * 86_400)
        queue.sync {
            for file in (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            where modified(file) < cutoff && file.lastPathComponent != Self.activeMarker {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    func removeAll() {
        queue.sync {
            try? handle?.close()
            handle = nil
            currentFile = nil
            for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where file.lastPathComponent != Self.activeMarker {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    /// All logs and crash reports in one text file, for sharing.
    func exportBundle() -> URL? {
        let parts = files().reversed().compactMap { file -> String? in
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
            return "===== \(file.lastPathComponent) =====\n\(text)"
        }
        guard !parts.isEmpty else { return nil }
        let stamp = dayFormatter.string(from: Date())
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("Lucent-diagnostics-\(stamp).txt")
        do {
            try parts.joined(separator: "\n\n").write(to: out, atomically: true, encoding: .utf8)
            return out
        } catch {
            return nil
        }
    }

    // MARK: - Unclean-exit marker

    static let activeMarker = ".session-active"

    func markActive(_ active: Bool) {
        let marker = folder.appendingPathComponent(Self.activeMarker)
        if active {
            FileManager.default.createFile(atPath: marker.path, contents: Data())
        } else {
            try? FileManager.default.removeItem(at: marker)
        }
    }

    func previousSessionWasActive() -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(Self.activeMarker).path)
    }

    private func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
    }
}
