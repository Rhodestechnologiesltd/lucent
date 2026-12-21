import AVKit
import Photos
import SwiftUI
import UIKit

/// One shot and the session it belongs to.
struct ViewerItem: Identifiable, Hashable {
    let shot: SessionShot
    let session: CameraSession
    var id: UUID { shot.id }

    static func == (lhs: ViewerItem, rhs: ViewerItem) -> Bool { lhs.shot.id == rhs.shot.id }
    func hash(into hasher: inout Hasher) { hasher.combine(shot.id) }
}

/// Full-screen viewer in the style of Photos: swipe between shots, pinch or double-tap to
/// zoom, swipe down to close, tap to hide the controls. Shows the full-quality photo from
/// the library when Lucent has access, and the session preview otherwise.
struct PhotoViewer: View {
    let library: SessionLibrary
    /// From the camera: a grid button that shows every session.
    var onShowAll: (() -> Void)? = nil
    @State private var items: [ViewerItem]
    @State private var index: Int
    @State private var zoomed = false
    @State private var dragOffset: CGFloat = 0
    @State private var chromeHidden = false
    @State private var fullAccess = false
    @State private var editing: ViewerItem?
    @State private var sharing: ShareFile?
    @State private var busy = false
    @State private var note: String?
    /// Edited photos shown at once while the full-size edit is written to the library.
    @State private var overrides: [UUID: UIImage] = [:]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    struct ShareFile: Identifiable {
        let id = UUID()
        let url: URL
    }

    init(library: SessionLibrary, items: [ViewerItem], start: Int, onShowAll: (() -> Void)? = nil) {
        self.library = library
        self.onShowAll = onShowAll
        _items = State(initialValue: items)
        _index = State(initialValue: min(max(start, 0), max(items.count - 1, 0)))
    }

    private var current: ViewerItem? { items.indices.contains(index) ? items[index] : nil }
    private var currentAsset: PHAsset? { fullAccess ? PhotoLibrary.asset(id: current?.shot.assetID) : nil }

    var body: some View {
        ZStack {
            Color.black
                .opacity(1 - min(abs(dragOffset) / 500, 0.7))
                .ignoresSafeArea()

            TabView(selection: $index) {
                ForEach(Array(items.enumerated()), id: \.element.id) { offset, item in
                    ViewerPage(library: library, item: item, fullAccess: fullAccess, isCurrent: offset == index,
                               override: overrides[item.shot.id],
                               onZoomChange: { zoomed = $0 },
                               onTap: { toggleChrome() })
                        .tag(offset)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
            .offset(y: dragOffset)
            .scaleEffect(1 - min(abs(dragOffset) / 2000, 0.15))
            .simultaneousGesture(dismissDrag)

            if !chromeHidden {
                chrome
                    .transition(.opacity)
            }
        }
        .statusBarHidden(chromeHidden)
        .preferredColorScheme(.dark)
        .task {
            fullAccess = await PhotoLibrary.requestFullAccess()
            prefetchAround()
        }
        .onChange(of: index) { _, _ in
            note = nil
            prefetchAround()
        }
        .onDisappear { ViewerLoader.stopPrefetching() }
        .fullScreenCover(item: $editing) { item in
            if let asset = PhotoLibrary.asset(id: item.shot.assetID) {
                PhotoEditorView(asset: asset, placeholder: overrides[item.shot.id] ?? currentImageHint(item),
                                onPreview: { preview in
                                    // The edit shows the moment Done is tapped.
                                    overrides[item.shot.id] = UIImage(cgImage: preview)
                                    note = "Saving edit…"
                                },
                                onFinished: { saved, preview in
                                    if let preview {
                                        Task { await library.updatePreviews(of: item.shot, in: item.session, from: preview) }
                                    }
                                    overrides[item.shot.id] = nil
                                    note = saved ? nil : "The edit could not be saved. Try again."
                                })
            }
        }
        .sheet(item: $sharing) { file in
            ShareSheet(items: [file.url])
                .presentationDetents([.medium, .large])
        }
    }

    // MARK: - Gestures

    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 20)
            .onChanged { value in
                guard !zoomed, abs(value.translation.height) > abs(value.translation.width) * 1.3 else { return }
                dragOffset = value.translation.height
            }
            .onEnded { value in
                if !zoomed && abs(dragOffset) > 120 {
                    dismiss()
                } else if reduceMotion {
                    dragOffset = 0
                } else {
                    withAnimation(.spring(duration: 0.28)) { dragOffset = 0 }
                }
            }
    }

    private func toggleChrome() {
        if reduceMotion {
            chromeHidden.toggle()
        } else {
            withAnimation(.easeInOut(duration: 0.18)) { chromeHidden.toggle() }
        }
    }

    // MARK: - Controls

    private var chrome: some View {
        VStack(spacing: 0) {
            HStack {
                circleButton("chevron.down", label: "Close") { dismiss() }
                Spacer()
                if let current {
                    VStack(spacing: 1) {
                        Text(current.shot.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                            .font(.system(.subheadline, weight: .semibold))
                        Text("\(current.shot.date.formatted(date: .omitted, time: .shortened)) · \(index + 1) of \(items.count)")
                            .font(.system(.caption).monospacedDigit())
                            .foregroundStyle(Palette.quiet)
                    }
                    .foregroundStyle(Palette.ink)
                }
                Spacer()
                if let onShowAll {
                    circleButton("square.grid.2x2", label: "All sessions") { onShowAll() }
                } else {
                    Color.clear.frame(width: 44, height: 44)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Palette.surround.opacity(0.6))

            Spacer()

            if let note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(Palette.ink)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Palette.scrim, in: Capsule())
                    .padding(.bottom, 8)
            }

            if !SubscriptionManager.shared.isPro && note == nil {
                // Said before sharing or saving, so nobody is surprised by the mark.
                Text("Free version: saved with the Lensora mark. Lensora Pro removes it from new shots.")
                    .font(.caption)
                    .foregroundStyle(Palette.quiet)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
            }

            HStack {
                circleButton("square.and.arrow.up", label: "Share") { Task { await share() } }
                    .disabled(busy)
                Spacer()
                if current?.shot.kind == .photo {
                    Button {
                        if currentAsset != nil {
                            editing = current
                        } else {
                            note = fullAccess
                                ? "This photo is no longer in your library."
                                : "Allow full Photos access in Settings › Lensora to edit."
                        }
                    } label: {
                        Text("Edit")
                            .font(.system(.body, weight: .semibold))
                            .foregroundStyle(Palette.onPlate)
                            .padding(.horizontal, 22)
                            .frame(minHeight: 36)
                            .background(Palette.plate, in: Capsule())
                            .frame(minHeight: 44)
                    }
                    .accessibilityHint("Adjust light and colour, crop, or apply a look")
                }
                Spacer()
                circleButton("trash", label: "Delete") { Task { await delete() } }
                    .disabled(busy || currentAsset == nil)
                    .opacity(currentAsset == nil ? 0.35 : 1)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .background(Palette.surround.opacity(0.6))
        }
    }

    private func circleButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .frame(width: 40, height: 40)
                .background(Palette.scrim, in: Circle())
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel(label)
    }

    private func prefetchAround() {
        guard fullAccess else { return }
        let ids = [index - 1, index + 1, index + 2].compactMap { i in
            items.indices.contains(i) ? items[i].shot.assetID : nil
        }
        ViewerLoader.prefetch(assetIDs: ids)
    }

    /// The image on screen, so the editor opens on it instead of a spinner.
    private func currentImageHint(_ item: ViewerItem) -> UIImage? {
        if let preview = library.previewURL(item.shot, in: item.session) {
            return ThumbnailCache.shared.cached(preview)
        }
        return nil
    }

    // MARK: - Actions

    /// Shares the original from the library (full quality, with its metadata), or the preview.
    private func share() async {
        guard let current else { return }
        busy = true
        defer { busy = false }
        if currentAsset != nil, let id = current.shot.assetID, let url = await ViewerLoader.exportOriginal(assetID: id) {
            sharing = ShareFile(url: url)
        } else if current.shot.kind == .video, let clip = library.clips[current.shot.id] {
            sharing = ShareFile(url: clip)
        } else if let preview = library.previewURL(current.shot, in: current.session) {
            sharing = ShareFile(url: preview)
        } else {
            note = "Share this from Photos."
        }
    }

    /// Deletes from the library. iOS asks the user to confirm.
    private func delete() async {
        guard let current, currentAsset != nil, let assetID = current.shot.assetID else { return }
        busy = true
        defer { busy = false }
        do {
            try await PhotoLibrary.delete(assetID: assetID)
        } catch {
            return   // Cancelled in iOS's confirmation, or not allowed.
        }
        library.remove(current.shot, from: current.session)
        items.remove(at: index)
        if items.isEmpty {
            dismiss()
        } else {
            index = min(index, items.count - 1)
        }
    }
}

/// One page: a zoomable photo or a playable video.
private struct ViewerPage: View {
    let library: SessionLibrary
    let item: ViewerItem
    let fullAccess: Bool
    let isCurrent: Bool
    /// An edit that is still being saved: shown straight away.
    let override: UIImage?
    var onZoomChange: (Bool) -> Void
    var onTap: () -> Void

    @State private var image: UIImage?
    @State private var hasLarge = false
    @State private var player: AVPlayer?

    var body: some View {
        Group {
            switch item.shot.kind {
            case .photo:
                ZoomableImage(image: override ?? image, onZoomChange: { zoomed in
                    onZoomChange(zoomed)
                    if zoomed { Task { await loadLarge() } }
                }, onTap: onTap)
            case .video:
                if let player {
                    VideoPlayer(player: player)
                } else {
                    ZoomableImage(image: image, onZoomChange: onZoomChange, onTap: onTap)
                        .overlay {
                            if fullAccess || library.clips[item.shot.id] != nil {
                                ProgressView().tint(.white)
                            } else {
                                Text("Play this video in Photos.")
                                    .font(.footnote)
                                    .foregroundStyle(.white)
                                    .padding(10)
                                    .background(Palette.scrim, in: Capsule())
                            }
                        }
                }
            }
        }
        .task(id: "\(fullAccess)-\(library.revision)-\(item.shot.assetID ?? "")") { await load() }
        .onChange(of: isCurrent) { _, now in
            // Like Photos: the video on screen plays, the ones beside it wait.
            if now { player?.play() } else { player?.pause() }
        }
        .onDisappear { player?.pause() }
    }

    private func load() async {
        // 1. Whatever is already decoded (instant), then Lucent's own preview.
        if image == nil {
            image = ThumbnailCache.shared.cached(library.thumbnailURL(item.shot, in: item.session))
        }
        if let preview = library.previewURL(item.shot, in: item.session),
           let decoded = await ThumbnailCache.shared.load(preview, revision: library.revision) {
            image = decoded
        } else if image == nil {
            image = await ThumbnailCache.shared.load(library.thumbnailURL(item.shot, in: item.session),
                                                     revision: library.revision)
        }
        // 2. The library version at screen size, decoded off the main thread.
        switch item.shot.kind {
        case .photo:
            hasLarge = false
            if fullAccess, let id = item.shot.assetID,
               let full = await ViewerLoader.image(assetID: id, size: ViewerLoader.screenSize).value {
                image = full
            }
        case .video:
            guard player == nil else { return }
            if let clip = library.clips[item.shot.id], FileManager.default.fileExists(atPath: clip.path) {
                player = AVPlayer(url: clip)
            } else if fullAccess, let id = item.shot.assetID,
                      let playerItem = await ViewerLoader.playerItem(assetID: id).value {
                player = AVPlayer(playerItem: playerItem)
            }
            if isCurrent { player?.play() }
        }
    }

    /// Zooming in: the sharper 12 MP version replaces the screen-sized one.
    private func loadLarge() async {
        guard !hasLarge, fullAccess, let id = item.shot.assetID else { return }
        hasLarge = true
        if let large = await ViewerLoader.image(assetID: id, size: ViewerLoader.zoomSize).value {
            image = large
        }
    }
}

/// Session thumbnails and previews, decoded once off the main thread and kept in memory.
@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSString, UIImage>()

    init() { cache.countLimit = 300 }

    func cached(_ url: URL) -> UIImage? { cache.object(forKey: url.path as NSString) }

    func load(_ url: URL, revision: Int) async -> UIImage? {
        let key = "\(url.path)#\(revision)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let path = url.path
        let decoded = await Task.detached(priority: .userInitiated) {
            Unchecked(UIImage(contentsOfFile: path)?.preparingForDisplay())
        }.value
        guard let image = decoded.value else { return nil }
        cache.setObject(image, forKey: key)
        cache.setObject(image, forKey: url.path as NSString)
        return image
    }
}

/// A session thumbnail that never blocks scrolling.
struct SessionThumbnail: View {
    let url: URL
    let revision: Int
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            }
        }
        .task(id: "\(url.path)#\(revision)") {
            if image == nil { image = ThumbnailCache.shared.cached(url) }
            image = await ThumbnailCache.shared.load(url, revision: revision) ?? image
        }
    }
}

/// Library loading, off the main thread, wrapped for Swift concurrency.
enum ViewerLoader {
    /// Enough for the largest iPhone screen; quick to load and decode.
    static let screenSize = CGSize(width: 1320, height: 2868)
    /// About 12 MP, for zooming in.
    static let zoomSize = CGSize(width: 3024, height: 4032)

    nonisolated(unsafe) private static let manager = PHCachingImageManager()

    private static func options() -> PHImageRequestOptions {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        options.resizeMode = .fast
        return options
    }

    static func image(assetID: String, size: CGSize) async -> Unchecked<UIImage?> {
        guard let asset = PhotoLibrary.asset(id: assetID) else { return Unchecked(nil) }
        let box: Unchecked<UIImage?> = await withCheckedContinuation { continuation in
            manager.requestImage(for: asset, targetSize: size, contentMode: .aspectFit,
                                 options: options()) { image, _ in
                continuation.resume(returning: Unchecked(image))
            }
        }
        // Decoding here, not while the page slides in, is what keeps swiping smooth.
        return Unchecked(box.value?.preparingForDisplay() ?? box.value)
    }

    /// Starts loading the shots next to the one on screen.
    static func prefetch(assetIDs: [String]) {
        guard !assetIDs.isEmpty else { return }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: assetIDs, options: nil)
        var list: [PHAsset] = []
        assets.enumerateObjects { asset, _, _ in if asset.mediaType == .image { list.append(asset) } }
        manager.startCachingImages(for: list, targetSize: screenSize, contentMode: .aspectFit, options: options())
    }

    static func stopPrefetching() { manager.stopCachingImagesForAllAssets() }

    static func playerItem(assetID: String) async -> Unchecked<AVPlayerItem?> {
        guard let asset = PhotoLibrary.asset(id: assetID) else { return Unchecked(nil) }
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .automatic
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in
                continuation.resume(returning: Unchecked(item))
            }
        }
    }

    /// Writes the current version of the photo or video to a temporary file for sharing.
    static func exportOriginal(assetID: String) async -> URL? {
        guard let asset = PhotoLibrary.asset(id: assetID) else { return nil }
        let resources = PHAssetResource.assetResources(for: asset)
        let preferred: [PHAssetResourceType] = asset.mediaType == .video
            ? [.fullSizeVideo, .video]
            : [.fullSizePhoto, .photo]
        guard let resource = preferred.lazy.compactMap({ type in resources.first { $0.type == type } }).first else {
            return nil
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Share", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(resource.originalFilename)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        do {
            try await PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options)
            return url
        } catch {
            return nil
        }
    }
}

/// A photo in a scroll view: pinch and double-tap to zoom, the way Photos does it.
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage?
    var onZoomChange: (Bool) -> Void
    var onTap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 6
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.decelerationRate = .fast
        scroll.backgroundColor = .clear

        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFit
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        imageView.frame = scroll.bounds
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = "Photo"
        scroll.addSubview(imageView)
        context.coordinator.imageView = imageView

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)
        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.singleTap))
        singleTap.require(toFail: doubleTap)
        scroll.addGestureRecognizer(singleTap)
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        context.coordinator.onZoomChange = onZoomChange
        context.coordinator.onTap = onTap
        if context.coordinator.imageView?.image !== image {
            context.coordinator.imageView?.image = image
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?
        var onZoomChange: (Bool) -> Void = { _ in }
        var onTap: () -> Void = {}
        private var wasZoomed = false

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            let zoomed = scrollView.zoomScale > 1.01
            if zoomed != wasZoomed {
                wasZoomed = zoomed
                onZoomChange(zoomed)
            }
        }

        @objc func doubleTap(_ recognizer: UITapGestureRecognizer) {
            guard let scroll = recognizer.view as? UIScrollView, let imageView else { return }
            if scroll.zoomScale > 1.01 {
                scroll.setZoomScale(1, animated: true)
            } else {
                let point = recognizer.location(in: imageView)
                let width = scroll.bounds.width / 2.5
                let height = scroll.bounds.height / 2.5
                scroll.zoom(to: CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height),
                            animated: true)
            }
        }

        @objc func singleTap() { onTap() }
    }
}

/// iOS's share sheet.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
