import Foundation

public struct SRGBColor: Equatable, Sendable {
    public let red, green, blue: Double

    public var relativeLuminance: Double {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
    public var prefersDarkText: Bool {
        let luminance = relativeLuminance
        return (luminance + 0.05) / 0.05 >= 1.05 / (luminance + 0.05)
    }
    public var cardOpacity: Double { 0.12 + 0.16 * (1 - relativeLuminance) }
}

public enum OKLCHColorInterpolator {
    private struct Anchor {
        let score, lightness, chroma, hue: Double
    }
    private static let anchors = [
        Anchor(score: 0, lightness: 0.72, chroma: 0.108, hue: 24),
        Anchor(score: 40, lightness: 0.82, chroma: 0.078, hue: 34),
        Anchor(score: 60, lightness: 0.86, chroma: 0.095, hue: 66),
        Anchor(score: 78, lightness: 0.86, chroma: 0.085, hue: 95),
        Anchor(score: 100, lightness: 0.83, chroma: 0.065, hue: 125)
    ]

    public static func color(for score: Double) -> SRGBColor {
        interpolatedColor(for: score, lightnessOffset: 0, chromaOffset: 0)
    }

    public static func accentColor(for score: Double) -> SRGBColor {
        interpolatedColor(for: score, lightnessOffset: -0.30, chromaOffset: 0.012)
    }

    private static func interpolatedColor(for score: Double, lightnessOffset: Double, chromaOffset: Double) -> SRGBColor {
        let value = score.isNaN ? 0 : min(100, max(0, score))
        let upper = anchors.firstIndex { $0.score >= value } ?? anchors.count - 1
        let a = anchors[max(0, upper - 1)], b = anchors[upper]
        let t = (value - a.score) / max(1, b.score - a.score)
        // Smoothstep keeps the hue monotonic and matches slopes at the anchors.
        let fraction = t * t * (3 - 2 * t)
        let lightness = a.lightness + fraction * (b.lightness - a.lightness) + lightnessOffset
        let chroma = a.chroma + fraction * (b.chroma - a.chroma) + chromaOffset
        let hue = (a.hue + fraction * (b.hue - a.hue)) * .pi / 180
        let x = chroma * cos(hue), y = chroma * sin(hue)
        // Inverse OKLab transform to linear sRGB, followed by sRGB transfer.
        let l = pow(lightness + 0.3963377774 * x + 0.2158037573 * y, 3)
        let m = pow(lightness - 0.1055613458 * x - 0.0638541728 * y, 3)
        let s = pow(lightness - 0.0894841775 * x - 1.2914855480 * y, 3)
        func encode(_ component: Double) -> Double {
            let c = min(1, max(0, component))
            return c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055
        }
        return SRGBColor(red: encode(4.0767416621*l - 3.3077115913*m + 0.2309699292*s),
                         green: encode(-1.2684380046*l + 2.6097574011*m - 0.3413193965*s),
                         blue: encode(-0.0041960863*l - 0.7034186147*m + 1.7076147010*s))
    }
}
