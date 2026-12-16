import CoreImage
import Foundation

/// A non-destructive edit: stored with the photo in the Photos library (as adjustment data), so
/// Lucent can reopen it with every slider where it was, and "Revert to Original" always works.
struct EditRecipe: Codable, Equatable, Sendable {
    static let formatIdentifier = "app.lucent.edit"
    static let formatVersion = "1"

    /// −2…+2 EV.
    var exposure: Double = 0
    /// −1…+1 each.
    var highlights: Double = 0
    var shadows: Double = 0
    var contrast: Double = 0
    var warmth: Double = 0
    var saturation: Double = 0
    /// iOS's own auto-adjustments, recalculated from the photo.
    var auto = false
    /// A Lucent look (file name in the Looks folder) and how strongly it is applied, 0…1.
    var lookID: String?
    var lookAmount: Double = 1
    /// Quarter turns counter-clockwise, 0…3.
    var quarterTurns = 0
    /// −15…+15 degrees, positive turns the picture clockwise.
    var straighten: Double = 0
    /// The kept area, 0…1 with the origin at the top left, after turning and straightening.
    var crop: CGRect?

    var isIdentity: Bool { self == EditRecipe() }
    var hasGeometry: Bool { quarterTurns % 4 != 0 || straighten != 0 || crop != nil }

    func encoded() throws -> Data { try JSONEncoder().encode(self) }
    static func decode(_ data: Data) -> EditRecipe? { try? JSONDecoder().decode(EditRecipe.self, from: data) }
}

/// Crop shapes offered in the editor. `nil` ratio = free.
enum CropAspect: String, CaseIterable, Identifiable, Sendable {
    case free, original, square, fourThree, threeFour, sixteenNine, nineSixteen

    var id: String { rawValue }

    var label: String {
        switch self {
        case .free: return "Free"
        case .original: return "Original"
        case .square: return "Square"
        case .fourThree: return "4:3"
        case .threeFour: return "3:4"
        case .sixteenNine: return "16:9"
        case .nineSixteen: return "9:16"
        }
    }

    /// Width divided by height, for an image of the given size.
    func ratio(for size: CGSize) -> CGFloat? {
        switch self {
        case .free: return nil
        case .original: return size.height > 0 ? size.width / size.height : nil
        case .square: return 1
        case .fourThree: return 4.0 / 3.0
        case .threeFour: return 3.0 / 4.0
        case .sixteenNine: return 16.0 / 9.0
        case .nineSixteen: return 9.0 / 16.0
        }
    }
}

/// The maths behind turning, straightening and cropping, kept free of UI so it can be tested.
enum EditGeometry {
    /// How much a picture must be enlarged after rotating by `degrees` so that no empty corner shows.
    static func straightenScale(width: CGFloat, height: CGFloat, degrees: Double) -> CGFloat {
        guard width > 0, height > 0, degrees != 0 else { return 1 }
        let angle = abs(degrees) * .pi / 180
        let long = max(width, height), short = min(width, height)
        return CGFloat(cos(angle)) + CGFloat(sin(angle)) * long / short
    }

    /// The largest centred crop with the given width/height ratio, in 0…1 units.
    static func centredCrop(ratio: CGFloat?, imageSize: CGSize) -> CGRect {
        guard let ratio, ratio > 0, imageSize.width > 0, imageSize.height > 0 else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let imageRatio = imageSize.width / imageSize.height
        if imageRatio > ratio {
            let width = ratio / imageRatio
            return CGRect(x: (1 - width) / 2, y: 0, width: width, height: 1)
        } else {
            let height = imageRatio / ratio
            return CGRect(x: 0, y: (1 - height) / 2, width: 1, height: height)
        }
    }

    /// A 0…1 top-left crop turned into Core Image's bottom-left pixel coordinates.
    static func pixelRect(normalized crop: CGRect, in extent: CGRect) -> CGRect {
        let clamped = crop.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        return CGRect(x: extent.minX + clamped.minX * extent.width,
                      y: extent.minY + (1 - clamped.maxY) * extent.height,
                      width: clamped.width * extent.width,
                      height: clamped.height * extent.height).integral
    }

    /// Keeps a crop inside the picture and at least 8% wide and tall.
    static func clamp(_ rect: CGRect) -> CGRect {
        let minSide: CGFloat = 0.08
        var r = rect.standardized
        r.size.width = min(max(r.width, minSide), 1)
        r.size.height = min(max(r.height, minSide), 1)
        r.origin.x = min(max(r.minX, 0), 1 - r.width)
        r.origin.y = min(max(r.minY, 0), 1 - r.height)
        return r
    }
}

/// One of iOS's auto-adjustment filters, recorded as name and settings so it can be re-applied
/// safely from any thread (a CIFilter object itself must not be shared).
struct AutoStep: @unchecked Sendable {
    let name: String
    let parameters: [String: Any]

    static func steps(for image: CIImage) -> [AutoStep] {
        image.autoAdjustmentFilters(options: [.redEye: false]).map { filter in
            var parameters: [String: Any] = [:]
            for key in filter.inputKeys where key != kCIInputImageKey {
                if let value = filter.value(forKey: key) { parameters[key] = value }
            }
            return AutoStep(name: filter.name, parameters: parameters)
        }
    }
}

/// Applies a recipe. The same code renders the live preview and the full-size result.
enum EditRenderer {
    nonisolated(unsafe) static let context = CIContext(options: [.cacheIntermediates: false])

    static func render(_ recipe: EditRecipe, image input: CIImage, look: LookCube?, auto: [AutoStep],
                       includeCrop: Bool = true) -> CIImage {
        var image = input

        if recipe.auto {
            for step in auto { image = image.applyingFilter(step.name, parameters: step.parameters) }
        }
        if recipe.exposure != 0 {
            image = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: recipe.exposure])
        }
        if recipe.shadows != 0 || recipe.highlights < 0 {
            image = image.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputShadowAmount": recipe.shadows,
                "inputHighlightAmount": 1 + min(recipe.highlights, 0),
            ])
        }
        if recipe.highlights > 0 {
            image = image.applyingFilter("CIToneCurve", parameters: [
                "inputPoint0": CIVector(x: 0, y: 0),
                "inputPoint1": CIVector(x: 0.25, y: 0.25),
                "inputPoint2": CIVector(x: 0.5, y: 0.5),
                "inputPoint3": CIVector(x: 0.75, y: 0.75 + 0.1 * recipe.highlights),
                "inputPoint4": CIVector(x: 1, y: 1),
            ])
        }
        if recipe.contrast != 0 || recipe.saturation != 0 {
            let saturation = recipe.saturation < 0 ? 1 + recipe.saturation : 1 + 0.8 * recipe.saturation
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: 1 + 0.3 * recipe.contrast,
                kCIInputSaturationKey: saturation,
                kCIInputBrightnessKey: 0,
            ])
        }
        if recipe.warmth != 0 {
            // Positive warmth: the target white point is warmer than daylight.
            image = image.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500, y: 0),
                "inputTargetNeutral": CIVector(x: 6500 + 2500 * recipe.warmth, y: 0),
            ])
        }
        if let look, recipe.lookAmount > 0, let sRGB = CGColorSpace(name: CGColorSpace.sRGB) {
            let looked = image.applyingFilter("CIColorCubeWithColorSpace", parameters: [
                "inputCubeDimension": look.dimension,
                "inputCubeData": look.data,
                "inputColorSpace": sRGB,
            ])
            image = recipe.lookAmount >= 0.999
                ? looked
                : image.applyingFilter("CIDissolveTransition", parameters: [
                    kCIInputTargetImageKey: looked,
                    kCIInputTimeKey: recipe.lookAmount,
                ])
        }

        // Geometry: turn, straighten, crop.
        switch ((recipe.quarterTurns % 4) + 4) % 4 {
        case 1: image = image.oriented(.left)
        case 2: image = image.oriented(.down)
        case 3: image = image.oriented(.right)
        default: break
        }
        if recipe.straighten != 0 {
            let extent = image.extent
            let scale = EditGeometry.straightenScale(width: extent.width, height: extent.height,
                                                     degrees: recipe.straighten)
            let angle = -CGFloat(recipe.straighten) * .pi / 180
            let transform = CGAffineTransform(translationX: extent.midX, y: extent.midY)
                .rotated(by: angle)
                .scaledBy(x: scale, y: scale)
                .translatedBy(x: -extent.midX, y: -extent.midY)
            image = image.transformed(by: transform).cropped(to: extent)
        }
        if includeCrop, let crop = recipe.crop {
            image = image.cropped(to: EditGeometry.pixelRect(normalized: crop, in: image.extent))
        }
        return image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
    }

    static func cgImage(_ image: CIImage) -> CGImage? {
        context.createCGImage(image, from: image.extent, format: .RGBA8,
                              colorSpace: CGColorSpace(name: CGColorSpace.displayP3))
    }

    /// Smaller copy for the live preview.
    static func downscaled(_ image: CIImage, longSide: CGFloat) -> CIImage {
        let scale = min(1, longSide / max(image.extent.width, image.extent.height))
        guard scale < 1 else { return image }
        return image.applyingFilter("CILanczosScaleTransform", parameters: [
            kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1,
        ])
    }
}
