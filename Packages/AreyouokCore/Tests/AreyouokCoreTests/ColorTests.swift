import XCTest
@testable import AreyouokCore

final class ColorTests: XCTestCase {
    func testClampsBoundsAndHandlesNonFiniteInputs() {
        XCTAssertEqual(OKLCHColorInterpolator.color(for: -20), OKLCHColorInterpolator.color(for: 0))
        XCTAssertEqual(OKLCHColorInterpolator.color(for: 120), OKLCHColorInterpolator.color(for: 100))
        XCTAssertEqual(OKLCHColorInterpolator.color(for: .nan), OKLCHColorInterpolator.color(for: 0))
        XCTAssertEqual(OKLCHColorInterpolator.color(for: -.infinity), OKLCHColorInterpolator.color(for: 0))
        XCTAssertEqual(OKLCHColorInterpolator.color(for: .infinity), OKLCHColorInterpolator.color(for: 100))
    }

    func testPaletteAnchorChannels() {
        let expected: [(score: Double, red: Double, green: Double, blue: Double)] = [
            (0,   0.879691, 0.536948, 0.515191), // Terracotta
            (40,  0.949341, 0.699604, 0.639306), // Coral
            (60,  0.988729, 0.772083, 0.555434), // Amber
            (78,  0.887076, 0.819741, 0.566759), // Sunlight yellow
            (100, 0.743018, 0.812869, 0.632537)  // Sage
        ]
        for anchor in expected {
            let color = OKLCHColorInterpolator.color(for: anchor.score)
            XCTAssertEqual(color.red, anchor.red, accuracy: 0.000001, "Score \(anchor.score)")
            XCTAssertEqual(color.green, anchor.green, accuracy: 0.000001, "Score \(anchor.score)")
            XCTAssertEqual(color.blue, anchor.blue, accuracy: 0.000001, "Score \(anchor.score)")
        }
    }

    func testPaletteContinuityAtInteriorAnchors() {
        let step = 0.01
        for score in [40.0, 60.0, 78.0] {
            let left = OKLCHColorInterpolator.color(for: score - step)
            let center = OKLCHColorInterpolator.color(for: score)
            let right = OKLCHColorInterpolator.color(for: score + step)
            for channel in [\SRGBColor.red, \.green, \.blue] {
                let leftSlope = (center[keyPath: channel] - left[keyPath: channel]) / step
                let rightSlope = (right[keyPath: channel] - center[keyPath: channel]) / step
                XCTAssertEqual(left[keyPath: channel], right[keyPath: channel], accuracy: 0.0001, "Score \(score)")
                XCTAssertEqual(leftSlope, rightSlope, accuracy: 0.0001, "Score \(score)")
            }
        }
    }

    func testHueContrastAndSRGBBoundsAcrossScale() {
        var previousHue = oklchHue(OKLCHColorInterpolator.color(for: 0))
        XCTAssertEqual(previousHue, 24, accuracy: 0.0001)
        for step in 0...400 {
            let score = Double(step) / 4
            let color = OKLCHColorInterpolator.color(for: score)
            let hue = oklchHue(color)
            XCTAssertGreaterThanOrEqual(hue, previousHue, "Score \(score)")
            previousHue = hue
            XCTAssertTrue([color.red, color.green, color.blue, color.cardOpacity].allSatisfy { (0...1).contains($0) }, "Score \(score)")
            let l = color.relativeLuminance
            let contrast = color.prefersDarkText ? (l + 0.05) / 0.05 : 1.05 / (l + 0.05)
            XCTAssertGreaterThanOrEqual(contrast, 4.5, "Score \(score)")
        }
        XCTAssertEqual(previousHue, 125, accuracy: 0.0001)
        XCTAssertFalse(SRGBColor(red: 0, green: 0, blue: 0).prefersDarkText)
    }

    private func oklchHue(_ color: SRGBColor) -> Double {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let red = linear(color.red), green = linear(color.green), blue = linear(color.blue)
        let l = cbrt(0.4122214708 * red + 0.5363325363 * green + 0.0514459929 * blue)
        let m = cbrt(0.2119034982 * red + 0.6806995451 * green + 0.1073969566 * blue)
        let s = cbrt(0.0883024619 * red + 0.2817188376 * green + 0.6299787005 * blue)
        let a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let b = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        return atan2(b, a) * 180 / .pi
    }
}
