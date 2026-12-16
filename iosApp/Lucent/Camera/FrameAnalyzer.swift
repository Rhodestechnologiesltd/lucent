@preconcurrency import AVFoundation
import CoreImage
import os

/// One rendered peaking overlay: coloured sharp edges on a transparent background,
/// already rotated to portrait and sized for the viewfinder.
struct PeakingFrame: @unchecked Sendable {
    let image: CGImage
}

/// Brightness distribution of the live preview.
struct HistogramFrame: Sendable, Equatable {
    /// 64 bins from black to white, scaled 0–1 for drawing (square-root scaled so small
    /// populations stay visible).
    let bins: [Float]
    /// Share of the frame that is pure black / pure white (clipped).
    let shadowsClipped: Double
    let highlightsClipped: Double
}

/// How much live analysis to do. Eased off as the phone heats up, before iOS has to slow the
/// camera itself.
enum AnalysisLoad: Int, Sendable {
    /// Peaking and false colour 15/s, look 30/s, histogram 10/s.
    case normal
    /// Everything at half rate.
    case reduced
    /// Peaking, false colour and look preview paused; histogram 4/s.
    case paused
}

/// How sharp an edge must be before peaking highlights it.
enum PeakingLevel: Sendable {
    case low, medium, high

    /// Edge strength threshold (0–1). Lower shows more edges.
    var threshold: Float {
        switch self {
        case .low: return 0.32
        case .medium: return 0.21
        case .high: return 0.13
        }
    }
}

/// Analyses live camera frames for the viewfinder: focus peaking and the histogram.
///
/// Runs on its own queue, separate from the session queue and the main thread. Peaking is limited
/// to ~15 overlays per second at 720 × 960, the histogram to ~10 per second from a sparse sample of
/// the brightness plane. Both describe the processed preview, not the RAW sensor data, and neither
/// ever touches the saved photo.
final class FrameAnalyzer: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {

    /// Called on the analysis queue. Set once, before the session starts.
    var onPeaking: (@Sendable (PeakingFrame?) -> Void)?
    var onHistogram: (@Sendable (HistogramFrame) -> Void)?
    /// Live preview with the selected look applied; nil when the look is removed.
    var onLook: (@Sendable (PeakingFrame?) -> Void)?

    private let peakingLevel = OSAllocatedUnfairLock<PeakingLevel?>(initialState: nil)
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var lastPeakingTime = CMTime.zero
    private var lastHistogramTime = CMTime.zero
    private let load = OSAllocatedUnfairLock(initialState: AnalysisLoad.normal)
    private var peakingInterval: CMTime { interval(perSecond: 15) }
    private var histogramInterval: CMTime {
        load.withLock { $0 } == .paused ? CMTime(value: 1, timescale: 4) : interval(perSecond: 10)
    }
    private let peakingHeight: CGFloat = 960

    private let look = OSAllocatedUnfairLock<LookCube?>(initialState: nil)
    private var lookFilter: CIFilter?
    private var lookFilterID: String?
    private var lastLookTime = CMTime.zero
    private var lookInterval: CMTime { interval(perSecond: 30) }
    private let lookHeight: CGFloat = 1200
    private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)

    /// Live false-colour view; nil when switched off.
    var onFalseColor: (@Sendable (PeakingFrame?) -> Void)?

    private let falseColorOn = OSAllocatedUnfairLock(initialState: false)
    private var lastFalseColorTime = CMTime.zero
    private var falseColorInterval: CMTime { interval(perSecond: 15) }
    private let falseColorHeight: CGFloat = 960
    /// No colour management: brightness is judged on the encoded (display) values, which is how
    /// video exposure levels (IRE) are read.
    private let encodedContext = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
    private lazy var falseColorRamp: CIImage = FalseColorScale.rampImage()

    private func interval(perSecond rate: Int32) -> CMTime {
        load.withLock { $0 } == .reduced ? CMTime(value: 2, timescale: rate) : CMTime(value: 1, timescale: rate)
    }

    func setLoad(_ level: AnalysisLoad) {
        let previous = load.withLock { state in
            let old = state
            state = level
            return old
        }
        if level == .paused && previous != .paused {
            // Clear the paused overlays so nothing stale stays on screen.
            onPeaking?(nil)
            onFalseColor?(nil)
            onLook?(nil)
        }
    }

    func setFalseColor(_ on: Bool) {
        let was = falseColorOn.withLock { state in
            let old = state
            state = on
            return old
        }
        if was && !on { onFalseColor?(nil) }
    }

    /// nil turns peaking off.
    func setPeaking(_ level: PeakingLevel?) {
        let wasOn = peakingLevel.withLock { state in
            let old = state != nil
            state = level
            return old
        }
        if wasOn && level == nil { onPeaking?(nil) }
    }

    /// nil removes the look from the viewfinder.
    func setLook(_ cube: LookCube?) {
        let hadLook = look.withLock { state in
            let old = state != nil
            state = cube
            return old
        }
        if hadLook && cube == nil { onLook?(nil) }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        if lastHistogramTime == .zero || CMTimeSubtract(time, lastHistogramTime) >= histogramInterval {
            lastHistogramTime = time
            if let histogram = Self.histogram(of: pixelBuffer) { onHistogram?(histogram) }
        }

        let paused = load.withLock { $0 } == .paused

        if !paused, let cube = look.withLock({ $0 }),
           lastLookTime == .zero || CMTimeSubtract(time, lastLookTime) >= lookInterval {
            lastLookTime = time
            if let frame = lookPreview(pixelBuffer, cube: cube) { onLook?(frame) }
        }

        if !paused, falseColorOn.withLock({ $0 }),
           lastFalseColorTime == .zero || CMTimeSubtract(time, lastFalseColorTime) >= falseColorInterval {
            lastFalseColorTime = time
            if let frame = falseColor(pixelBuffer) { onFalseColor?(frame) }
        }

        if !paused, let level = peakingLevel.withLock({ $0 }),
           lastPeakingTime == .zero || CMTimeSubtract(time, lastPeakingTime) >= peakingInterval {
            lastPeakingTime = time
            if let frame = peaking(pixelBuffer, level: level) { onPeaking?(frame) }
        }
    }

    // MARK: - Peaking

    private func peaking(_ pixelBuffer: CVPixelBuffer, level: PeakingLevel) -> PeakingFrame? {
        // Sensor frames arrive in landscape; the viewfinder is portrait.
        let upright = CIImage(cvPixelBuffer: pixelBuffer).oriented(.right)
        let scale = peakingHeight / upright.extent.height
        let small = upright.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let bounds = small.extent

        let edgeMask = small
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
            .applyingFilter("CIEdges", parameters: [kCIInputIntensityKey: 6])
            .applyingFilter("CIColorThreshold", parameters: ["inputThreshold": level.threshold])

        let highlight = CIImage(color: CIColor(red: 0.31, green: 0.83, blue: 0.92)).cropped(to: bounds)
        let transparent = CIImage(color: .clear).cropped(to: bounds)
        let overlay = highlight.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: transparent,
            kCIInputMaskImageKey: edgeMask,
        ])

        guard let image = context.createCGImage(overlay, from: bounds) else { return nil }
        return PeakingFrame(image: image)
    }

    // MARK: - False colour

    /// Replaces brightness with colour bands (see `FalseColorScale`); everything else is shown
    /// in grey. Computed from the preview stream, so it is a guide, not a measurement of the file.
    private func falseColor(_ pixelBuffer: CVPixelBuffer) -> PeakingFrame? {
        let upright = CIImage(cvPixelBuffer: pixelBuffer).oriented(.right)
        let scale = falseColorHeight / upright.extent.height
        let small = upright.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let mapped = small.applyingFilter("CIColorMap", parameters: ["inputGradientImage": falseColorRamp])
        guard let image = encodedContext.createCGImage(mapped, from: small.extent) else { return nil }
        return PeakingFrame(image: image)
    }

    // MARK: - Look preview

    /// The live frame through the look's colour cube. An approximation of the final photo:
    /// the preview stream is not processed exactly like a captured photo.
    private func lookPreview(_ pixelBuffer: CVPixelBuffer, cube: LookCube) -> PeakingFrame? {
        let upright = CIImage(cvPixelBuffer: pixelBuffer).oriented(.right)
        let scale = lookHeight / upright.extent.height
        let small = upright.transformed(by: CGAffineTransform(scaleX: scale, y: scale))

        if lookFilterID != cube.id {
            let filter = CIFilter(name: "CIColorCubeWithColorSpace")
            filter?.setValue(cube.dimension, forKey: "inputCubeDimension")
            filter?.setValue(cube.data, forKey: "inputCubeData")
            filter?.setValue(sRGB, forKey: "inputColorSpace")
            lookFilter = filter
            lookFilterID = cube.id
        }
        guard let filter = lookFilter else { return nil }
        filter.setValue(small, forKey: kCIInputImageKey)
        guard let output = filter.outputImage,
              let image = context.createCGImage(output, from: small.extent) else { return nil }
        return PeakingFrame(image: image)
    }

    // MARK: - Histogram

    /// Reads the brightness (Y) plane directly, sampling a sparse grid of about 360 × 270 points.
    private static func histogram(of pixelBuffer: CVPixelBuffer) -> HistogramFrame? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard CVPixelBufferGetPlaneCount(pixelBuffer) > 0,
              let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else { return nil }

        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        // 10-bit frames (HDR, Apple Log) store each sample in 16 bits, value in the top bits.
        let tenBit = format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            || format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        // Video-range frames put black at 16 and white at 235 (of 255); stretch to 0–255.
        let videoRange = format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            || format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        let step = max(1, min(width, height) / 270)
        func sample(_ row: UnsafeRawPointer, _ x: Int) -> Int {
            let raw = tenBit ? Int(row.load(fromByteOffset: x * 2, as: UInt16.self) >> 8)
                             : Int(row.load(fromByteOffset: x, as: UInt8.self))
            guard videoRange else { return raw }
            return min(255, max(0, (raw - 16) * 255 / 219))
        }

        var counts = [Int](repeating: 0, count: 64)
        var total = 0
        var black = 0
        var white = 0
        var y = 0
        while y < height {
            let row = UnsafeRawPointer(base) + y * rowBytes
            var x = 0
            while x < width {
                let value = sample(row, x)
                counts[value >> 2] += 1
                if value <= 2 { black += 1 } else if value >= 253 { white += 1 }
                total += 1
                x += step
            }
            y += step
        }

        guard total > 0, let peak = counts.max(), peak > 0 else { return nil }
        let bins = counts.map { Float((Double($0) / Double(peak)).squareRoot()) }
        return HistogramFrame(
            bins: bins,
            shadowsClipped: Double(black) / Double(total),
            highlightsClipped: Double(white) / Double(total))
    }
}
