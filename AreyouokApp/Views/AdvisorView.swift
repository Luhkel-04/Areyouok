import SwiftUI
import AreyouokCore

struct AdvisorView: View {
    @Environment(\.appLanguage) private var language
    let store: AssessmentStore
    @State private var path = NavigationPath()
    @State private var openingID: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isDockHidden) private var isDockHidden
    private enum Destination: Hashable { case contents }

    var body: some View {
        NavigationStack(path: $path) {
            MetricsPage(store: store, title: language.ui("收纳盒")) {
                Text(language.ui("主动向 AI 发起的解读、提问、分析和计划会收在这里，方便回看、收藏和管理。"))
                    .font(.subheadline)
                Button(action: openBox) {
                    let records = store.aiInboxRecords
                    VStack(spacing: 16) {
                        InboxBoxIllustration(hasRecords: !records.isEmpty, opening: openingID == nil ? 0 : 1)
                            .frame(width: 204, height: 144)
                            .accessibilityHidden(true)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 16) { counts(records) }
                            VStack(spacing: 6) { counts(records) }
                        }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.opacity(0.74))
                    }
                    .padding(.vertical, 26)
                    .padding(.horizontal, 14)
                    .contentShape(Rectangle())
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .accessibilityHint(language.ui("打开收纳内容"))
                .containerRelativeFrame(.vertical) { height, _ in max(260, height * 0.63) }
            }
            .onDisappear {
                if path.isEmpty { openingID = nil }
            }
            .refreshable { await store.refreshForeground() }
            .navigationDestination(for: Destination.self) { _ in InboxContentsView(store: store) }
        }
        .onChange(of: path.count, initial: true) { _, depth in
            isDockHidden.wrappedValue = depth > 0
            if depth == 0 { openingID = nil }
        }
    }

    @ViewBuilder private func counts(_ records: [AIInboxRecord]) -> some View {
        Text(language.ui("%@ 条记录", records.count)).monospacedDigit()
        Label(language.ui("%@ 个收藏", records.filter(\.isStarred).count), systemImage: "star").monospacedDigit()
    }

    private func openBox() {
        guard path.isEmpty, openingID == nil else { return }
        if reduceMotion {
            path.append(Destination.contents)
            return
        }
        let id = UUID()
        withAnimation(.easeInOut(duration: 0.32)) {
            openingID = id
        } completion: {
            guard openingID == id, path.isEmpty else { return }
            path.append(Destination.contents)
        }
    }
}

private struct InboxBoxIllustration: View, Animatable {
    let hasRecords: Bool
    var opening: CGFloat

    var animatableData: CGFloat {
        get { opening }
        set { opening = newValue }
    }

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 204, y: size.height / 144)
            let outline = GraphicsContext.Shading.foreground
            let stroke = StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round)
            let rim = Path { path in
                path.move(to: CGPoint(x: 29, y: 72))
                path.addLine(to: CGPoint(x: 51, y: 47))
                path.addQuadCurve(to: CGPoint(x: 58, y: 44), control: CGPoint(x: 54, y: 44))
                path.addLine(to: CGPoint(x: 146, y: 44))
                path.addQuadCurve(to: CGPoint(x: 153, y: 47), control: CGPoint(x: 150, y: 44))
                path.addLine(to: CGPoint(x: 175, y: 72))
                path.closeSubpath()
            }
            context.fill(rim, with: .color(Color(red: 0.76, green: 0.55, blue: 0.30).opacity(0.10 + 0.14 * opening)))
            context.stroke(rim, with: outline, style: stroke)

            let lid = Path { path in
                let edge = 72 - opening * 62
                let spread = 73 - opening * 20
                path.move(to: CGPoint(x: 51, y: 45))
                path.addLine(to: CGPoint(x: 102 - spread, y: edge))
                path.addQuadCurve(to: CGPoint(x: 108 - spread, y: edge + 1), control: CGPoint(x: 105 - spread, y: edge + 1))
                path.addLine(to: CGPoint(x: 96 + spread, y: edge + 1))
                path.addQuadCurve(to: CGPoint(x: 102 + spread, y: edge), control: CGPoint(x: 99 + spread, y: edge + 1))
                path.addLine(to: CGPoint(x: 153, y: 45))
                path.closeSubpath()
            }
            context.fill(lid, with: .color(Color(red: 1, green: 0.97, blue: 0.89).opacity(0.42)))
            context.stroke(lid, with: outline, style: stroke)

            if hasRecords && opening > 0 {
                var papers = context
                papers.opacity = opening
                for shift in [CGFloat(7), 0] {
                    let paper = CGRect(x: 76 + shift, y: 66 - opening * 39 - shift, width: 54, height: 40)
                    let shape = Path(roundedRect: paper, cornerRadius: 4)
                    papers.fill(shape, with: .color(Color(red: 1, green: 0.98, blue: 0.93).opacity(0.88)))
                    papers.stroke(shape, with: .color(.black.opacity(0.42)), style: .init(lineWidth: 1))
                    let lines = Path { path in
                        for line in 0..<2 {
                            let y = paper.minY + 10 + CGFloat(line * 6)
                            path.move(to: CGPoint(x: paper.minX + 8, y: y))
                            path.addLine(to: CGPoint(x: paper.minX + (line == 0 ? 31 : 24), y: y))
                        }
                    }
                    papers.stroke(lines, with: .color(.black.opacity(0.30)), style: stroke)
                }
            }

            let front = Path(roundedRect: CGRect(x: 28, y: 72, width: 148, height: 49), cornerRadius: 9)
            context.fill(front, with: .color(Color(red: 1, green: 0.98, blue: 0.93).opacity(0.28)))
            context.stroke(front, with: outline, style: stroke)
            context.stroke(Path(roundedRect: CGRect(x: 89, y: 90, width: 26, height: 8), cornerRadius: 4),
                           with: outline, style: stroke)
        }
        .foregroundStyle(.opacity(0.67))
    }
}

private extension AIInboxRecord.Kind {
    func title(in language: AppLanguage) -> String {
        switch self {
        case .interpretation: language.ui("状态解读")
        case .decision: language.ui("问一问")
        case .metricsAnalysis: language.ui("数据分析")
        case .improvementPlan: language.ui("改进计划")
        }
    }
}

private struct InboxContentsView: View {
    @Environment(\.appLanguage) private var language
    let store: AssessmentStore
    @State private var kind: AIInboxRecord.Kind?
    @State private var starredOnly = false

    var body: some View {
        MetricsPage(store: store, title: language.ui("收纳内容")) {
            ViewThatFits(in: .horizontal) {
                HStack { filters }
                VStack(alignment: .leading) { filters }
            }
            let records = store.aiInboxRecords.filter {
                (kind == nil || $0.kind == kind) && (!starredOnly || $0.isStarred)
            }
            if records.isEmpty {
                ContentUnavailableView(starredOnly ? language.ui("还没有收藏的记录") : language.ui("暂无记录"), systemImage: "tray",
                                       description: Text(language.ui("在今日页长按圆环，主动生成的 AI 结果会收在这里。")))
            } else {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(AIInboxRecord.Kind.allCases, id: \.self) { section in
                        let group = records.filter { $0.kind == section }
                        if !group.isEmpty {
                            Text(section.title(in: language)).font(.headline).padding(.top, 6).accessibilityAddTraits(.isHeader)
                            ForEach(group) { record in
                                InboxRecordRow(record: record,
                                               star: { store.toggleInboxStar(id: record.id) },
                                               delete: { store.deleteInboxRecord(id: record.id) })
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var filters: some View {
        Picker(language.ui("分区"), selection: $kind) {
            Text(language.ui("全部")).tag(nil as AIInboxRecord.Kind?)
            ForEach(AIInboxRecord.Kind.allCases, id: \.self) { item in
                Text(item.title(in: language)).tag(Optional(item))
            }
        }
        .pickerStyle(.menu)
        Toggle(language.ui("仅看收藏"), isOn: $starredOnly)
            .fixedSize(horizontal: true, vertical: false)
    }
}

private struct InboxRecordRow: View {
    @Environment(\.appLanguage) private var language
    let record: AIInboxRecord
    let star: () -> Void
    let delete: () -> Void
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var metadata: String {
        var parts: [String] = []
        if case .improvementPlan(let plan, let days) = record.payload {
            parts.append(plan.horizon == .shortTerm ? language.ui("短线恢复") : language.ui("长线规划"))
            if let days { parts.append(language.ui("近 %@ 天", days)) }
        }
        if let score = record.scoreAtCreation { parts.append(language.ui("活力 %@ 分", score)) }
        parts.append(record.createdAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: language.locale)))
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { expanded.toggle() }
                } label: {
                    HStack(alignment: .center, spacing: 8) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption)
                        VStack(alignment: .leading, spacing: 4) {
                            Text((record.language ?? .zhHans) == language || expanded ? record.title : language.ui("查看原文")).font(.subheadline.weight(.semibold)).lineLimit(expanded ? nil : 2)
                            Text(metadata).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityValue(expanded ? language.ui("已展开") : language.ui("已折叠"))
                Button(action: star) {
                    Image(systemName: record.isStarred ? "star.fill" : "star").frame(width: 44, height: 44)
                }
                .accessibilityLabel(record.isStarred ? language.ui("取消收藏") : language.ui("收藏"))
            }
            if expanded {
                Divider()
                InboxPayloadView(payload: record.payload)
                Button(role: .destructive, action: delete) { Label(language.ui("删除记录"), systemImage: "trash") }
                    .font(.footnote)
            }
        }
        .buttonStyle(.plain)
        .metricCard()
        .onChange(of: language) { _, _ in expanded = false }
    }
}

struct InboxPayloadView: View {
    @Environment(\.appLanguage) private var language
    let payload: AIInboxRecord.Payload

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch payload {
            case .interpretation(let advice):
                field(language.ui("解读"), advice.summary)
                lines(language.ui("行动建议"), advice.actionAdvice)
                lines(language.ui("主要依据"), advice.keyDrivers)
                if let insight = advice.mismatchInsight { field(language.ui("体感与分数"), insight) }
                if let tags = advice.extractedTags { field(language.ui("自查标签"), tags.joined(separator: " · ")) }
                field(language.ui("数据可信度"), advice.dataConfidenceNote)
                field(language.ui("提醒"), cautionTitle(advice.cautionLevel))
            case .decision(let question, let advice):
                field(language.ui("提问"), question)
                field(language.ui("判断"), advice.verdict.title(in: language))
                field(language.ui("原因"), advice.reason)
                field(language.ui("建议"), advice.suggestion)
                field(language.ui("提醒"), cautionTitle(advice.cautionLevel))
            case .metricsAnalysis(let result):
                field(language.ui("总体概览"), result.overview)
                field(language.ui("表现较好的维度"), result.strengths)
                field(language.ui("需要关注的信号"), result.signalsToWatch)
                field(language.ui("数据完整度"), result.completenessNote)
            case .improvementPlan(let plan, _):
                Text(plan.headline).font(.headline)
                field(language.ui("当前依据"), plan.diagnosis)
                lines(language.ui("行动步骤"), plan.actionSteps)
                field(language.ui("观察重点"), plan.focusNote)
                field(language.ui("数据可信度"), plan.confidenceNote)
                field(language.ui("提醒"), cautionTitle(plan.cautionLevel))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func field(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(value).font(.subheadline)
        }
    }

    @ViewBuilder private func lines(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            field(title, items.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n"))
        }
    }

    private func cautionTitle(_ level: CautionLevel) -> String {
        switch level {
        case .normal: language.ui("按平常节奏")
        case .paceDown: language.ui("放缓节奏")
        case .restNow: language.ui("先休息")
        case .safetyAlert: language.ui("安全提示")
        }
    }
}
