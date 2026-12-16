import CoreImage
import XCTest
@testable import Lucent

final class EditRecipeTests: XCTestCase {

    private func blank(_ width: CGFloat, _ height: CGFloat) -> CIImage {
        CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
    }

    func testNewRecipeChangesNothing() {
        XCTAssertTrue(EditRecipe().isIdentity)
        XCTAssertFalse(EditRecipe().hasGeometry)
        let out = EditRenderer.render(EditRecipe(), image: blank(400, 300), look: nil, auto: [])
        XCTAssertEqual(out.extent, CGRect(x: 0, y: 0, width: 400, height: 300))
    }

    func testRecipeSurvivesSavingAndReopening() throws {
        var recipe = EditRecipe()
        recipe.exposure = 0.7
        recipe.warmth = -0.3
        recipe.lookID = "Kodak 2383.cube"
        recipe.quarterTurns = 1
        recipe.crop = CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.6)
        let reopened = EditRecipe.decode(try recipe.encoded())
        XCTAssertEqual(reopened, recipe)
    }

    func testQuarterTurnSwapsWidthAndHeight() {
        var recipe = EditRecipe()
        recipe.quarterTurns = 1
        let out = EditRenderer.render(recipe, image: blank(400, 300), look: nil, auto: [])
        XCTAssertEqual(out.extent.size, CGSize(width: 300, height: 400))
    }

    func testCropKeepsTheChosenArea() {
        var recipe = EditRecipe()
        recipe.crop = CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        let out = EditRenderer.render(recipe, image: blank(400, 300), look: nil, auto: [])
        XCTAssertEqual(out.extent, CGRect(x: 0, y: 0, width: 200, height: 150))
    }

    func testStraighteningKeepsTheFrameSize() {
        var recipe = EditRecipe()
        recipe.straighten = 8
        let out = EditRenderer.render(recipe, image: blank(400, 300), look: nil, auto: [])
        XCTAssertEqual(out.extent.size, CGSize(width: 400, height: 300))
    }

    func testStraightenScale() {
        XCTAssertEqual(EditGeometry.straightenScale(width: 400, height: 300, degrees: 0), 1)
        // 10° on 4:3 needs about 1.22× so no empty corner shows.
        XCTAssertEqual(EditGeometry.straightenScale(width: 400, height: 300, degrees: 10), 1.216, accuracy: 0.005)
        XCTAssertEqual(EditGeometry.straightenScale(width: 400, height: 300, degrees: -10), 1.216, accuracy: 0.005)
    }

    func testCentredCropShapes() {
        let photo = CGSize(width: 3, height: 4)   // portrait 3:4
        let square = EditGeometry.centredCrop(ratio: 1, imageSize: photo)
        XCTAssertEqual(square.width, 1, accuracy: 0.0001)
        XCTAssertEqual(square.height, 0.75, accuracy: 0.0001)
        XCTAssertEqual(square.minY, 0.125, accuracy: 0.0001)
        let wide = EditGeometry.centredCrop(ratio: 16.0 / 9.0, imageSize: photo)
        XCTAssertEqual(wide.width * 3 / (wide.height * 4), 16.0 / 9.0, accuracy: 0.0001)
        XCTAssertEqual(EditGeometry.centredCrop(ratio: nil, imageSize: photo), CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    func testTopLeftCropBecomesBottomLeftPixels() {
        let extent = CGRect(x: 0, y: 0, width: 400, height: 300)
        // The top half in screen terms is the upper half in Core Image (y from 150).
        let top = EditGeometry.pixelRect(normalized: CGRect(x: 0, y: 0, width: 1, height: 0.5), in: extent)
        XCTAssertEqual(top, CGRect(x: 0, y: 150, width: 400, height: 150))
    }

    func testClampKeepsCropInsideAndNotTooSmall() {
        let r = EditGeometry.clamp(CGRect(x: 0.95, y: -0.2, width: 0.01, height: 0.5))
        XCTAssertGreaterThanOrEqual(r.width, 0.08)
        XCTAssertLessThanOrEqual(r.maxX, 1)
        XCTAssertGreaterThanOrEqual(r.minY, 0)
    }

    func testAspectRatios() {
        XCTAssertNil(CropAspect.free.ratio(for: CGSize(width: 3, height: 4)))
        XCTAssertEqual(CropAspect.original.ratio(for: CGSize(width: 3, height: 4)) ?? 0, 0.75, accuracy: 0.0001)
        XCTAssertEqual(CropAspect.sixteenNine.ratio(for: .zero) ?? 0, 16.0 / 9.0, accuracy: 0.0001)
    }
}
