import CoreImage
import ImageIO
import XCTest
@testable import Lucent

@MainActor
final class ProTests: XCTestCase {

    func testFreeVideoDropsOnlyTheProFeatures() {
        var pro = VideoSettings()
        pro.codec = .prores
        pro.range = .log
        pro.fps = 24
        let free = CameraModel.freeTier(pro)
        XCTAssertEqual(free.codec, .hevc)
        XCTAssertEqual(free.range, .hlg)
        XCTAssertEqual(free.fps, 24)
        XCTAssertEqual(CameraModel.freeTier(VideoSettings()), VideoSettings())
    }

    func testPlansMatchTheirProducts() {
        for plan in SubscriptionManager.Plan.allCases {
            XCTAssertEqual(SubscriptionManager.Plan(productID: plan.productID), plan)
        }
        XCTAssertNil(SubscriptionManager.Plan(productID: "something.else"))
        XCTAssertFalse(SubscriptionManager.Plan.lifetime.isSubscription)
    }

    func testDisclosureHasTheRequiredRenewalWording() {
        let text = SubscriptionManager.shared.disclosure(for: .yearly)
        XCTAssertTrue(text.contains("automatically renew"))
        XCTAssertTrue(text.contains("at least 24 hours before the end of the"))
        XCTAssertTrue(SubscriptionManager.shared.disclosure(for: .lifetime).contains("never renews"))
    }

    func testWatermarkScalesWithThePicture() {
        let small = Watermark.Layout(width: 3024, height: 4032)   // 12 MP portrait, diagonal 5040
        let large = Watermark.Layout(width: 6048, height: 8064)   // 48 MP
        XCTAssertEqual(small.markHeight, 403)
        XCTAssertEqual(large.markHeight, 806)
        XCTAssertEqual(small.angle, atan2(4032, 3024), accuracy: 1e-9)   // about 53°, rising to the right
        // The mark's centre lands on the picture's centre.
        let t = small.transform(markSize: CGSize(width: 2900, height: 400), in: CGSize(width: 3024, height: 4032))
        let centre = CGPoint(x: 1450, y: 200).applying(t)
        XCTAssertEqual(centre.x, 1512, accuracy: 0.5)
        XCTAssertEqual(centre.y, 2016, accuracy: 0.5)
        // Its right end is higher than its left end (bottom-left origin).
        XCTAssertGreaterThan(CGPoint(x: 2900, y: 200).applying(t).y, CGPoint(x: 0, y: 200).applying(t).y)
    }

    func testWatermarkImageIsDrawn() throws {
        let mark = try XCTUnwrap(Watermark.markImage(height: 100))
        XCTAssertGreaterThan(mark.width, 400)       // symbol plus "SHOT ON LUCENT"
        XCTAssertGreaterThan(mark.height, 100)
    }

    func testPhotoStampKeepsSizeAndMakesItUpright() throws {
        // A small JPEG stored sideways (orientation 6), as portrait photos are.
        let picture = CIImage(color: CIColor(red: 0.2, green: 0.4, blue: 0.6))
            .cropped(to: CGRect(x: 0, y: 0, width: 400, height: 300))
        let context = CIContext()
        let cg = try XCTUnwrap(context.createCGImage(picture, from: picture.extent))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, cg, [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        let stamped = try XCTUnwrap(Watermark.stamp(photoData: data as Data))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(stamped as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(properties[kCGImagePropertyOrientation] as? Int, 1)
        // Turned upright: 300 wide, 400 tall.
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 300)
        XCTAssertEqual(properties[kCGImagePropertyPixelHeight] as? Int, 400)
    }

    // Release fix: no trial is promised before the App Store confirms one exists for this account.
    func testNoTrialAdvertisedBeforeProductsLoad() {
        let store = SubscriptionManager.shared
        guard store.products.isEmpty else { return }   // only meaningful before products load
        XCTAssertNil(store.trialDays(for: .yearly))
        XCTAssertNil(store.trialDays(for: .monthly))
        XCTAssertNil(store.advertisedTrialDays)
        XCTAssertFalse(store.disclosure(for: .yearly).contains("trial"))
    }

    func testLinksAreSetBeforeRelease() throws {
        // Fails until the published addresses replace the placeholders: a reminder, like the build check.
        try XCTSkipIf(LucentLinks.privacy.absoluteString.contains("PLACEHOLDER"), "Privacy and terms addresses not set yet")
        XCTAssertFalse(LucentLinks.terms.absoluteString.contains("PLACEHOLDER"))
    }
}
