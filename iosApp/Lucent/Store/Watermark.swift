import AVFoundation
import CoreImage
import CoreText
import ImageIO
import QuartzCore
import UniformTypeIdentifiers

/// The free version's "SHOT ON LENSORA" mark, drawn into photos and videos before they are
/// saved, so it is part of the picture in Photos. Lucent Pro saves without it.
///
/// Size and place: centred on the picture as it is viewed, along its diagonal (rising from
/// bottom-left to top-right), about 60% of the diagonal long, white at 60% with a faint shadow.
enum Watermark {

    struct Layout: Equatable {
        /// Height of the lockup (symbol and words); its length is about 7.3 times this.
        let markHeight: CGFloat
        /// Angle of the picture's diagonal, in radians, counter-clockwise from horizontal.
        let angle: CGFloat
        /// How strongly the mark shows over the picture.
        static let opacity: CGFloat = 0.6

        init(width: CGFloat, height: CGFloat) {
            markHeight = (hypot(width, height) * 0.08).rounded()
            angle = atan2(height, width)
        }

        init(size: CGSize) { self.init(width: size.width, height: size.height) }

        /// Places a mark of `size` (its own origin bottom-left) centred and turned along the diagonal
        /// of a picture of `canvas` whose origin is bottom-left.
        func transform(markSize size: CGSize, in canvas: CGSize) -> CGAffineTransform {
            CGAffineTransform(translationX: -size.width / 2, y: -size.height / 2)
                .concatenating(CGAffineTransform(rotationAngle: angle))
                .concatenating(CGAffineTransform(translationX: canvas.width / 2, y: canvas.height / 2))
        }
    }

    /// The mark placed over a picture (bottom-left origin, CIImage coordinates).
    private static func composite(over picture: CIImage) -> CIImage? {
        let extent = picture.extent
        let layout = Layout(size: extent.size)
        guard let mark = markImage(height: layout.markHeight, opacity: Layout.opacity) else { return nil }
        let faded = CIImage(cgImage: mark)
        let place = layout.transform(markSize: CGSize(width: mark.width, height: mark.height), in: extent.size)
            .concatenating(CGAffineTransform(translationX: extent.minX, y: extent.minY))
        return faded.transformed(by: place, highQualityDownsample: true).composited(over: picture).cropped(to: extent)
    }

    // MARK: - The mark

    /// The lockup as an image: the Lucent symbol and "SHOT ON LENSORA", white, on transparent.
    static func markImage(height: CGFloat, opacity: CGFloat = 1) -> CGImage? {
        let h = max(height, 12)
        let fontSize = h * 0.5
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, fontSize, nil)
            ?? CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
        let white = CGColor(red: 1, green: 1, blue: 1, alpha: 0.92)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): white,
            NSAttributedString.Key(kCTKernAttributeName as String): fontSize * 0.16,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "SHOT ON LENSORA", attributes: attributes))
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let textWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))

        let pad = (h * 0.15).rounded(.up)           // room for the shadow
        let gap = h * 0.3
        let width = Int((pad * 2 + h + gap + textWidth).rounded(.up))
        let height = Int((pad * 2 + h).rounded(.up))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        context.setAlpha(opacity)          // fades the symbol, the words and their shadow together
        context.setShadow(offset: CGSize(width: 0, height: -h * 0.02), blur: h * 0.08,
                          color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35))
        context.setFillColor(white)

        // The symbol, from its 100-unit design (top-left origin) into the bitmap (bottom-left).
        let scale = h / 100
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: pad + x * scale, y: pad + (100 - y) * scale)
        }
        let path = CGMutablePath()
        path.move(to: point(22, 26))
        path.addLine(to: point(40, 15))
        path.addLine(to: point(40, 70))
        path.addLine(to: point(78, 70))
        path.addLine(to: point(78, 85))
        path.addLine(to: point(22, 85))
        path.closeSubpath()
        path.addEllipse(in: CGRect(x: pad + (67 - 7.5) * scale, y: pad + (100 - 37 - 7.5) * scale,
                                   width: 15 * scale, height: 15 * scale))
        context.addPath(path)
        context.fillPath()

        // The words, centred on the symbol.
        let baseline = pad + h / 2 - (ascent - descent) / 2
        context.textPosition = CGPoint(x: pad + h + gap, y: baseline)
        CTLineDraw(line, context)
        return context.makeImage()
    }

    // MARK: - Photos

    /// The same photo with the mark, upright, with its metadata (camera, exposure, location)
    /// kept. Returns nil if the photo could not be read, so the caller can decide what to save.
    static func stamp(_ photo: CapturedPhoto) -> CapturedPhoto? {
        guard let data = photo.processed, let stamped = stamp(photoData: data) else { return nil }
        // RAW cannot carry a mark and is Pro only; a free photo is the processed image alone.
        return CapturedPhoto(processed: stamped, raw: nil)
    }

    /// The mark drawn onto an upright picture (used by the editor after a crop).
    static func marked(_ picture: CIImage) -> CIImage {
        composite(over: picture) ?? picture
    }

    static func stamp(photoData data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source),
              var properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let picture = CIImage(data: data, options: [.applyOrientationProperty: true])
        else { return nil }

        let extent = picture.extent
        guard let composed = composite(over: picture) else { return nil }

        let space = picture.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3)!
        guard let rendered = EditRenderer.context.createCGImage(composed, from: extent, format: .RGBA8,
                                                                colorSpace: space) else { return nil }

        // The pixels are now upright, so the orientation tag says so.
        properties[kCGImagePropertyOrientation] = 1
        if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            properties[kCGImagePropertyTIFFDictionary] = tiff
        }
        properties[kCGImageDestinationLossyCompressionQuality] = 0.9

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, type, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, rendered, properties as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    // MARK: - Videos

    enum VideoError: Error { case noVideoTrack, cannotExport }

    /// A copy of the video with the mark, written next to the original. Video and sound are
    /// re-encoded (HEVC); this takes a little while for long clips.
    static func stamp(videoAt source: URL) async throws -> URL {
        let asset = AVURLAsset(url: source)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoError.noVideoTrack
        }
        let natural = try await videoTrack.load(.naturalSize)
        let transform = try await videoTrack.load(.preferredTransform)
        let fps = try await videoTrack.load(.nominalFrameRate)
        let duration = try await asset.load(.duration)
        let range = CMTimeRange(start: .zero, duration: duration)

        let composition = AVMutableComposition()
        guard let compositionVideo = composition.addMutableTrack(withMediaType: .video,
                                                                 preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw VideoError.cannotExport }
        try compositionVideo.insertTimeRange(range, of: videoTrack, at: .zero)
        for audio in try await asset.loadTracks(withMediaType: .audio) {
            if let compositionAudio = composition.addMutableTrack(withMediaType: .audio,
                                                                  preferredTrackID: kCMPersistentTrackID_Invalid) {
                try compositionAudio.insertTimeRange(range, of: audio, at: .zero)
            }
        }

        // The picture as it is viewed (portrait recordings are stored turned, with a transform).
        let turned = CGRect(origin: .zero, size: natural).applying(transform)
        let display = CGSize(width: abs(turned.width), height: abs(turned.height))

        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: compositionVideo)
        layerInstruction.setTransform(transform, at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = range
        instruction.layerInstructions = [layerInstruction]

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = display
        videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(fps.rounded(), 1)))
        videoComposition.instructions = [instruction]

        // Core Animation draws the mark on every frame (its origin is the bottom-left corner).
        let layout = Layout(size: display)
        let parent = CALayer()
        parent.frame = CGRect(origin: .zero, size: display)
        let videoLayer = CALayer()
        videoLayer.frame = parent.frame
        parent.addSublayer(videoLayer)
        if let mark = markImage(height: layout.markHeight, opacity: Layout.opacity) {
            let size = CGSize(width: mark.width, height: mark.height)
            let markLayer = CALayer()
            markLayer.contents = mark
            // Centred and turned along the diagonal (this layer tree is bottom-left origin, so a
            // positive angle rises to the right, as on photos).
            markLayer.bounds = CGRect(origin: .zero, size: size)
            markLayer.position = CGPoint(x: display.width / 2, y: display.height / 2)
            markLayer.setAffineTransform(CGAffineTransform(rotationAngle: layout.angle))
            parent.addSublayer(markLayer)
        }
        videoComposition.animationTool = AVVideoCompositionCoreAnimationTool(
            postProcessingAsVideoLayer: videoLayer, in: parent)

        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHEVCHighestQuality)
        else { throw VideoError.cannotExport }
        export.videoComposition = videoComposition
        export.metadata = try await asset.load(.metadata)
        let output = source.deletingLastPathComponent()
            .appendingPathComponent("Recording-marked-\(UUID().uuidString).mov")
        do {
            try await export.export(to: output, as: .mov)
        } catch {
            // A half-written file would otherwise be "recovered" next launch next to its source.
            try? FileManager.default.removeItem(at: output)
            throw error
        }
        return output
    }
}
