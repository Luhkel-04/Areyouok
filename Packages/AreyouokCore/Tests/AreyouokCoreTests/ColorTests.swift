import XCTest
@testable import AreyouokCore

final class ColorTests: XCTestCase {
    func testClampsBoundsAndHandlesNonFiniteInputs() {
        XCTAssertEqual(OKLCHColorInterpolator.color(for: -20), OKLCHColorInterpolator.color(for: 0))
        XCTAssertEqual(OKLCHColorInterpolator.color(for: .nan), OKLCHColorInterpolator.color(for: 0))
        XCTAssertEqual(OKLCHColorInterpolator.color(for: .infinity), OKLCHColorInterpolator.color(for: 100))
    }
    func testPaletteAnchorsAndContinuity() {
        let blue = OKLCHColorInterpolator.color(for: 40)
        let green = OKLCHColorInterpolator.color(for: 65)
        let orange = OKLCHColorInterpolator.color(for: 100)
        XCTAssertGreaterThan(blue.blue, blue.red)
        XCTAssertGreaterThan(green.green, green.red)
        XCTAssertGreaterThan(orange.red, orange.blue)
        for anchor in [40.0, 65.0] {
            let left = OKLCHColorInterpolator.color(for: anchor - 0.001)
            let right = OKLCHColorInterpolator.color(for: anchor + 0.001)
            XCTAssertEqual(left.red, right.red, accuracy: 0.0001)
            XCTAssertEqual(left.green, right.green, accuracy: 0.0001)
            XCTAssertEqual(left.blue, right.blue, accuracy: 0.0001)
        }
    }
    func testForegroundContrastAndSRGBBoundsAcrossScale() {
        for score in 0...100 {
            let color = OKLCHColorInterpolator.color(for: Double(score))
            XCTAssertTrue([color.red, color.green, color.blue, color.cardOpacity].allSatisfy { (0...1).contains($0) })
            let l = color.relativeLuminance
            let contrast = color.prefersDarkText ? (l + 0.05) / 0.05 : 1.05 / (l + 0.05)
            XCTAssertGreaterThanOrEqual(contrast, 4.5)
        }
        XCTAssertFalse(SRGBColor(red: 0, green: 0, blue: 0).prefersDarkText)
    }
}
