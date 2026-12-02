import SwiftUI
import AreyouokCore

struct WatchVitalityBackground: View {
    let score: Int?

    var body: some View {
        let base = score.map { Color(OKLCHColorInterpolator.color(for: Double($0))) } ?? Color(white: 0.90)
        let paper = Color(red: 0.98, green: 0.94, blue: 0.88)
        Group {
            if #available(watchOS 11, *) {
                MeshGradient(width: 3, height: 3,
                             points: [[0, 0], [0.5, 0], [1, 0], [0, 0.5], [0.55, 0.45], [1, 0.5], [0, 1], [0.5, 1], [1, 1]],
                             colors: [paper, base, base, paper, base, paper, base, base, paper])
            } else {
                ZStack {
                    LinearGradient(colors: [paper, base], startPoint: .topLeading, endPoint: .bottomTrailing)
                    RadialGradient(colors: [paper.opacity(0.65), .clear], center: .bottomTrailing,
                                   startRadius: 0, endRadius: 160)
                }
            }
        }
        .ignoresSafeArea()
    }
}

extension View {
    func watchPageBackground(score: Int?) -> some View {
        self
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(WatchAppearance.ink(score))
            .containerBackground(for: .tabView) { WatchVitalityBackground(score: score) }
    }

    func watchNavigationBackground(score: Int?) -> some View {
        self
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(WatchAppearance.ink(score))
            .background { WatchVitalityBackground(score: score) }
            .containerBackground(for: .navigation) { WatchVitalityBackground(score: score) }
    }

    func watchCard() -> some View {
        self
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.42), in: RoundedRectangle(cornerRadius: 14))
    }
}

enum WatchAppearance {
    static func ink(_ score: Int?) -> Color {
        OKLCHColorInterpolator.color(for: Double(score ?? 75)).prefersDarkText ? .black : .white
    }

    static func accent(_ score: Int) -> Color {
        Color(OKLCHColorInterpolator.accentColor(for: Double(score)))
    }
}

struct WatchPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 32)
            .padding(.horizontal, 8)
            .background(Color(white: 0.16).opacity(configuration.isPressed ? 0.75 : 1), in: Capsule())
    }
}

struct WatchSafetyAlertCard: View {
    let advice: VitalityAdvice

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("明显不适", systemImage: "exclamationmark.triangle.fill")
                .font(.caption2.bold())
            Text(advice.headline).font(.footnote.bold())
            ForEach(advice.actionAdvice, id: \.self) { Text($0).font(.caption2) }
        }
        .foregroundStyle(.white)
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 0.40, green: 0.12, blue: 0.10), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

extension Color {
    fileprivate init(_ rgb: SRGBColor) { self.init(red: rgb.red, green: rgb.green, blue: rgb.blue) }
}

extension Feeling {
    var watchLabel: String {
        switch self {
        case .unreported: "尚未填写"
        case .great: "状态绝佳"
        case .normal: "状态正常"
        case .tired: "有点疲惫"
        case .unwell: "明显不适"
        }
    }
}

extension ActivityContext {
    var watchLabel: String {
        switch self {
        case .work: "工作"
        case .fitness: "健身"
        case .outdoors: "户外"
        case .rest: "休息"
        case .other: "其他"
        }
    }
}
