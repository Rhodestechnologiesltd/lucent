import XCTest
@testable import Lucent

/// Contrast of the Direction A tokens (WCAG: 4.5:1 for text, 3:1 for large text and signals).
final class ThemeTests: XCTestCase {

    func testTextIsReadableOnSurroundAndDeck() {
        for background in [Tokens.surround, Tokens.deck] {
            XCTAssertGreaterThanOrEqual(Tokens.contrast(Tokens.textPrimary, background), 7)
            XCTAssertGreaterThanOrEqual(Tokens.contrast(Tokens.textSecondary, background), 4.5)
        }
    }

    func testPlateTextIsReadable() {
        XCTAssertGreaterThanOrEqual(Tokens.contrast(Tokens.onPlate, Tokens.textPrimary), 7)
    }

    func testSignalsStandOutFromTheDeck() {
        for signal in [Tokens.focus, Tokens.warning, Tokens.record] {
            XCTAssertGreaterThanOrEqual(Tokens.contrast(signal, Tokens.deck), 3)
        }
    }

    func testBannerTextIsReadableOnAmber() {
        XCTAssertGreaterThanOrEqual(Tokens.contrast(Tokens.onPlate, Tokens.warning), 4.5)
    }

    func testContrastFormulaKnownValues() {
        XCTAssertEqual(Tokens.contrast(0xFFFFFF, 0x000000), 21, accuracy: 0.01)
        XCTAssertEqual(Tokens.contrast(0x777777, 0x777777), 1, accuracy: 0.001)
    }
}
