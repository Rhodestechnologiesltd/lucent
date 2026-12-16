import Foundation

/// Where recordings are written while in progress. Unlike the temporary folder, it survives a
/// crash or a forced quit, so an unfinished recording can be recovered at the next launch.
/// Finished recordings leave it straight away (to Photos, and to the cache for playback).
enum RecordingFolder {
    static let url: URL = {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Video is large and already saved to Photos: keep it out of device backups.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var excluded = folder
        try? excluded.setResourceValues(values)
        return folder
    }()

    /// Movie files left behind by an earlier session that did not finish.
    static func leftovers() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return names.filter { $0.hasSuffix(".mov") }.map { url.appendingPathComponent($0) }
    }
}
