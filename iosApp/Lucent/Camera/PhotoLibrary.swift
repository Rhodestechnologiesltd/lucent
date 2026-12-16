import Foundation
import Photos

/// Saves finished photos to the user's library with add-only access. Full access is asked for
/// separately, only when the session viewer opens, to show, edit and delete what Lucent took.
enum PhotoLibrary {

    /// Carries the new asset's ID out of the change block.
    private final class CreatedID: @unchecked Sendable { var value: String? }

    /// Saves one capture as a single library item. With RAW formats the HEIF is the main image
    /// and the DNG is attached to it, so Photos shows them as one RAW + HEIF photo.
    @discardableResult
    static func save(_ photo: CapturedPhoto) async throws -> String? {
        try await requestAccess()
        let processed = photo.processed
        // Photos identifies a RAW file by its .dng file name, so the DNG goes in as a file,
        // the way Apple's own RAW sample does it. The temporary file is moved, not copied.
        let rawFile: URL? = try photo.raw.map { data in
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension("dng")
            try data.write(to: url, options: .atomic)
            return url
        }
        defer { if let rawFile { try? FileManager.default.removeItem(at: rawFile) } }

        let created = CreatedID()
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            created.value = request.placeholderForCreatedAsset?.localIdentifier
            let moveOptions = PHAssetResourceCreationOptions()
            moveOptions.shouldMoveFile = true
            if let processed {
                request.addResource(with: .photo, data: processed, options: nil)
                if let rawFile {
                    request.addResource(with: .alternatePhoto, fileURL: rawFile, options: moveOptions)
                }
            } else if let rawFile {
                request.addResource(with: .photo, fileURL: rawFile, options: moveOptions)
            }
        }
        return created.value
    }

    /// Saves an extra image, such as a copy with a look applied, as its own library item.
    static func saveImage(_ data: Data) async throws {
        try await requestAccess()
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
        }
    }

    /// Saves a recorded movie. With `keepFile`, Photos gets a copy and the file stays for
    /// in-app playback; otherwise the file is moved into the library.
    @discardableResult
    static func saveVideo(_ file: URL, keepFile: Bool = false) async throws -> String? {
        defer { if !keepFile { try? FileManager.default.removeItem(at: file) } }
        try await requestAccess()
        let name = filename(extension: "MOV")
        let created = CreatedID()
        try await PHPhotoLibrary.shared().performChanges {
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = !keepFile
            options.originalFilename = name
            let request = PHAssetCreationRequest.forAsset()
            created.value = request.placeholderForCreatedAsset?.localIdentifier
            request.addResource(with: .video, fileURL: file, options: options)
        }
        return created.value
    }

    // MARK: - Full access (viewer and editor)

    /// Asks once for full access. Limited access also works for what Lucent saved itself.
    static func requestFullAccess() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return status == .authorized || status == .limited
    }

    // MARK: - Changes from the viewer and editor
    //
    // Photos runs these blocks on its own background queue. They are written here, outside any
    // SwiftUI view, on purpose: a block written inside a view is main-thread-only in Swift 6, and
    // the app is stopped (_dispatch_assert_queue_fail) when Photos calls it from elsewhere.
    // Callers pass the asset's ID, a plain string, so nothing unsafe crosses threads.

    static func delete(assetID: String) async throws {
        guard let asset = asset(id: assetID) else { return }
        let target = Unchecked(asset)
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets([target.value] as NSArray)
        }
    }

    static func commitEdit(_ output: Unchecked<PHContentEditingOutput>, assetID: String) async throws {
        guard let asset = asset(id: assetID) else { throw CameraError.photosAccessDenied }
        let target = Unchecked(asset)
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest(for: target.value).contentEditingOutput = output.value
        }
    }

    static func revertEdits(assetID: String) async throws {
        guard let asset = asset(id: assetID) else { return }
        let target = Unchecked(asset)
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest(for: target.value).revertAssetContentToOriginal()
        }
    }

    /// The photo ready for editing. With Lucent's own earlier edit, this is the original image
    /// plus that edit's settings, so the edit can be changed instead of stacked.
    static func editingInput(assetID: String, reopenLucentEdits: Bool = true) async -> Unchecked<PHContentEditingInput?> {
        guard let asset = asset(id: assetID) else { return Unchecked(nil) }
        let options = PHContentEditingInputRequestOptions()
        options.isNetworkAccessAllowed = true
        options.canHandleAdjustmentData = { data in
            reopenLucentEdits
                && data.formatIdentifier == EditRecipe.formatIdentifier
                && data.formatVersion == EditRecipe.formatVersion
        }
        return await withCheckedContinuation { continuation in
            asset.requestContentEditingInput(with: options) { input, _ in
                continuation.resume(returning: Unchecked(input))
            }
        }
    }

    /// Whether the photo has edits from any app (Lucent or Photos).
    static func hasEdits(assetID: String) -> Bool {
        guard let asset = asset(id: assetID) else { return false }
        return PHAssetResource.assetResources(for: asset).contains { $0.type == .adjustmentData }
    }

    static var hasFullAccess: Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return status == .authorized || status == .limited
    }

    static func asset(id: String?) -> PHAsset? {
        guard let id else { return nil }
        return PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
    }

    /// "Lucent_20261211_135028.MOV": readable in Photos and when exported.
    private static func filename(extension ext: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return "Lucent_\(formatter.string(from: Date())).\(ext)"
    }

    private static func requestAccess() async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw CameraError.photosAccessDenied }
    }
}
