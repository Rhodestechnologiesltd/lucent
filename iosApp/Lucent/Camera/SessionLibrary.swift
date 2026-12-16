import AVFoundation
import ImageIO
import Observation
import UIKit
import UniformTypeIdentifiers

/// One photo or video taken during a session. Only small previews are kept by Lucent;
/// the originals are in the Photos library (Lucent never reads the library back).
struct SessionShot: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case photo, video }

    let id: UUID
    let kind: Kind
    let date: Date
    /// File names inside the session's folder.
    let thumbnailName: String
    /// Photos only: a screen-sized JPEG for viewing.
    let previewName: String?
    /// The item in the Photos library (full quality, editing). Absent in older sessions.
    var assetID: String?
}

/// One use of the camera: from opening Lucent until it is closed.
struct CameraSession: Codable, Identifiable, Sendable {
    let id: UUID
    let started: Date
    var shots: [SessionShot]

    var title: String {
        let day = started.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))
        let time = started.formatted(date: .omitted, time: .shortened)
        return "\(day) · \(time)"
    }

    var summary: String {
        let photos = shots.filter { $0.kind == .photo }.count
        let videos = shots.count - photos
        var parts: [String] = []
        if photos > 0 { parts.append(photos == 1 ? "1 photo" : "\(photos) photos") }
        if videos > 0 { parts.append(videos == 1 ? "1 video" : "\(videos) videos") }
        return parts.joined(separator: " · ")
    }
}

/// Previews of what was shot, grouped by session, kept on this device only.
/// Each shot keeps a 240 px thumbnail (and a 2048 px preview for photos), so 30 sessions of
/// 50 photos use roughly 0.5 GB at most; older sessions are removed beyond that.
@MainActor
@Observable
final class SessionLibrary {
    private(set) var current: CameraSession
    private(set) var past: [CameraSession] = []
    /// Videos of this session can be played back from Lucent's cache until the app is closed.
    private(set) var clips: [UUID: URL] = [:]

    static let keepSessions = 30

    private let root: URL

    init(root: URL? = nil) {
        let base = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sessions", isDirectory: true)
        self.root = base
        current = CameraSession(id: UUID(), started: Date(), shots: [])
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        Self.removeOldClips()
    }

    var lastShot: SessionShot? { current.shots.first }

    func folder(for session: CameraSession) -> URL {
        root.appendingPathComponent(session.id.uuidString, isDirectory: true)
    }

    func thumbnailURL(_ shot: SessionShot, in session: CameraSession) -> URL {
        folder(for: session).appendingPathComponent(shot.thumbnailName)
    }

    func previewURL(_ shot: SessionShot, in session: CameraSession) -> URL? {
        shot.previewName.map { folder(for: session).appendingPathComponent($0) }
    }

    // MARK: - Adding

    /// Adds a photo the moment it is taken, before it is saved to Photos, so tapping the
    /// thumbnail right after the shutter always opens this photo. The small thumbnail comes from
    /// the one embedded in the file (instant); the larger preview follows in the background.
    func beginPhoto(_ data: Data) async -> UUID? {
        let folder = folder(for: current)
        let id = UUID()
        let made = await Task.detached(priority: .userInitiated) { () -> Bool in
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let small = Self.thumbnail(source, maxPixels: 240, fast: true) else { return false }
            return Self.writeJPEG(small, to: folder.appendingPathComponent("\(id.uuidString)-t.jpg"), quality: 0.8)
        }.value
        guard made else {
            AppLog.warning("Session preview could not be made for a photo", .photo)
            return nil
        }
        append(SessionShot(id: id, kind: .photo, date: Date(),
                           thumbnailName: "\(id.uuidString)-t.jpg", previewName: "\(id.uuidString)-p.jpg"))
        Task {
            await Task.detached(priority: .utility) {
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let large = Self.thumbnail(source, maxPixels: 2048) else { return }
                _ = Self.writeJPEG(large, to: folder.appendingPathComponent("\(id.uuidString)-p.jpg"), quality: 0.85)
            }.value
            revision += 1
        }
        return id
    }

    /// A video, the moment recording has been kept for playback (before it reaches Photos).
    func beginVideo(_ clip: URL) async -> UUID? {
        let folder = folder(for: current)
        let id = UUID()
        let made = await Task.detached(priority: .userInitiated) { () -> Bool in
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: clip))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 480, height: 480)
            guard let frame = try? await generator.image(at: .zero).image else { return false }
            return Self.writeJPEG(frame, to: folder.appendingPathComponent("\(id.uuidString)-t.jpg"), quality: 0.8)
        }.value
        guard made else {
            AppLog.warning("Session preview could not be made for a video", .video)
            return nil
        }
        clips[id] = clip
        append(SessionShot(id: id, kind: .video, date: Date(),
                           thumbnailName: "\(id.uuidString)-t.jpg", previewName: nil))
        return id
    }

    /// Links a shot to its item in Photos once saving has finished.
    func setAsset(_ assetID: String?, for shotID: UUID) {
        guard let assetID, let index = current.shots.firstIndex(where: { $0.id == shotID }) else { return }
        current.shots[index].assetID = assetID
        save(current)
        revision += 1
    }

    /// A playback copy was removed; the viewer plays that clip from Photos instead.
    func forgetClip(_ url: URL) {
        for (id, clip) in clips where clip == url { clips[id] = nil }
    }

    /// Saving to Photos failed: the shot does not exist, so its preview goes too.
    func discard(_ shotID: UUID) {
        guard let shot = current.shots.first(where: { $0.id == shotID }) else { return }
        remove(shot, from: current)
    }

    // MARK: - Session boundaries

    // A session is one use of the camera: it starts when the camera opens (app launch, or
    // coming back to Lucent from the home screen, another app or the lock screen) and ends when
    // the camera is left. Control Centre, notifications and permission prompts do not end it.

    @ObservationIgnored private var leftCamera = false

    func noteBackground() { leftCamera = true }

    func noteActive() {
        guard leftCamera else { return }
        leftCamera = false
        current = CameraSession(id: UUID(), started: Date(), shots: [])
        loadPast()
    }

    private func append(_ shot: SessionShot) {
        current.shots.insert(shot, at: 0)
        save(current)
        prune()
    }

    // MARK: - Changes from the viewer

    /// Bumped when previews change on disk, so views reload their images.
    private(set) var revision = 0

    /// After an edit: the session previews show the edited photo.
    func updatePreviews(of shot: SessionShot, in session: CameraSession, from image: CGImage) async {
        let thumb = thumbnailURL(shot, in: session)
        let preview = previewURL(shot, in: session)
        nonisolated(unsafe) let source = image
        await Task.detached(priority: .utility) {
            guard let data = Self.jpegData(source) ,
                  let cgSource = CGImageSourceCreateWithData(data as CFData, nil) else { return }
            if let small = Self.thumbnail(cgSource, maxPixels: 240) {
                _ = Self.writeJPEG(small, to: thumb, quality: 0.8)
            }
            if let preview, let large = Self.thumbnail(cgSource, maxPixels: 2048) {
                _ = Self.writeJPEG(large, to: preview, quality: 0.85)
            }
        }.value
        revision += 1
    }

    /// After a delete in the viewer: the preview goes too.
    func remove(_ shot: SessionShot, from session: CameraSession) {
        try? FileManager.default.removeItem(at: thumbnailURL(shot, in: session))
        if let preview = previewURL(shot, in: session) { try? FileManager.default.removeItem(at: preview) }
        clips[shot.id] = nil
        if session.id == current.id {
            current.shots.removeAll { $0.id == shot.id }
            save(current)
        } else if var changed = past.first(where: { $0.id == session.id }) {
            changed.shots.removeAll { $0.id == shot.id }
            save(changed)
            loadPast()
        }
        revision += 1
    }

    // MARK: - Loading and clearing

    /// Reads earlier sessions from disk, newest first.
    func loadPast() {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        past = folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("session.json")) else { return nil }
            return try? decoder.decode(CameraSession.self, from: data)
        }
        .filter { $0.id != current.id && !$0.shots.isEmpty }
        .sorted { $0.started > $1.started }
    }

    /// Removes every saved preview (photos and videos in the Photos library are not touched).
    func clearAll() {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        past = []
        current.shots = []
        clips = [:]
    }

    private func save(_ session: CameraSession) {
        guard let data = try? JSONEncoder().encode(session) else { return }
        try? data.write(to: folder(for: session).appendingPathComponent("session.json"), options: .atomic)
    }

    private func prune() {
        loadPast()
        guard past.count >= Self.keepSessions else { return }
        for old in past.dropFirst(Self.keepSessions - 1) {
            try? FileManager.default.removeItem(at: folder(for: old))
        }
        loadPast()
    }

    /// Clips kept for playback only live for one session (the originals are in Photos).
    private static func removeOldClips() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let files = (try? FileManager.default.contentsOfDirectory(at: caches, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.lastPathComponent.hasPrefix("LastClip-") {
            try? FileManager.default.removeItem(at: file)
        }
    }

    // MARK: - Image helpers

    /// `fast` uses the thumbnail already inside the file when it is big enough.
    nonisolated private static func thumbnail(_ source: CGImageSource, maxPixels: Int, fast: Bool = false) -> CGImage? {
        let options: [CFString: Any] = [
            (fast ? kCGImageSourceCreateThumbnailFromImageIfAbsent : kCGImageSourceCreateThumbnailFromImageAlways): true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    nonisolated private static func jpegData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    nonisolated private static func writeJPEG(_ image: CGImage, to url: URL, quality: Double) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image,
                                   [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }
}
