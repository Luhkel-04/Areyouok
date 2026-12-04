import SwiftUI
import AreyouokCore

struct AdvisorView: View {
    let store: AssessmentStore
    @State private var path = NavigationPath()
    @Environment(\.isDockHidden) private var isDockHidden
    private enum Destination: Hashable { case contents }

    var body: some View {
        NavigationStack(path: $path) {
            MetricsPage(store: store, title: "收纳盒") {
                Text("主动向 AI 发起的解读、提问、分析和计划会收在这里，方便回看、收藏和管理。")
                    .font(.subheadline)
                NavigationLink(value: Destination.contents) {
                    let records = store.aiInboxRecords
                    VStack(spacing: 16) {
                        InboxBoxIllustration(hasRecords: !records.isEmpty)
                            .frame(width: 144, height: 102)
                            .accessibilityHidden(true)
                        HStack(spacing: 12) {
                            Text("\(records.count) 条记录")
                            Label("\(records.filter(\.isStarred).count) 个收藏", systemImage: "star")
                            Image(systemName: "chevron.right").font(.caption)
                        }
                        .font(.subheadline.weight(.medium))
                    }
                    .padding(.vertical, 38)
                    .frame(maxWidth: 380)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 28))
                    .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(.primary.opacity(0.10)) }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .accessibilityHint("打开收纳内容")
                .containerRelativeFrame(.vertical) { height, _ in max(246, height * 0.63) }
            }
            .refreshable { await store.refreshForeground() }
            .navigationDestination(for: Destination.self) { _ in InboxContentsView(store: store) }
        }
        .onChange(of: path.count, initial: true) { _, depth in isDockHidden.wrappedValue = depth > 0 }
    }
}

private struct InboxBoxIllustration: View {
    let hasRecords: Bool

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 144, y: size.height / 102)
            let green = Color(red: 0.25, green: 0.40, blue: 0.33)
            let opening = Path { path in
                path.move(to: CGPoint(x: 12, y: 57))
                path.addLine(to: CGPoint(x: 31, y: 27))
                path.addQuadCurve(to: CGPoint(x: 38, y: 23), control: CGPoint(x: 33, y: 23))
                path.addLine(to: CGPoint(x: 106, y: 23))
                path.addQuadCurve(to: CGPoint(x: 113, y: 27), control: CGPoint(x: 111, y: 23))
                path.addLine(to: CGPoint(x: 132, y: 57))
                path.closeSubpath()
            }
            context.fill(opening, with: .color(green.opacity(0.85)))
            if hasRecords {
                for offset in [0, 8] {
                    let paper = CGRect(x: 41 - offset, y: 8 + offset, width: 71, height: 54)
                    context.fill(Path(roundedRect: paper, cornerRadius: 5), with: .color(.white))
                    context.stroke(Path(roundedRect: paper, cornerRadius: 5), with: .color(green.opacity(0.32)), lineWidth: 1)
                    for line in 0..<2 {
                        let rect = CGRect(x: paper.minX + 10, y: paper.minY + 10 + CGFloat(line * 7),
                                          width: line == 0 ? 38 : 25, height: 2)
                        context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(green.opacity(0.32)))
                    }
                }
            }
            let front = Path { path in
                path.move(to: CGPoint(x: 12, y: 55))
                path.addLine(to: CGPoint(x: 48, y: 55))
                path.addQuadCurve(to: CGPoint(x: 60, y: 65), control: CGPoint(x: 51, y: 65))
                path.addLine(to: CGPoint(x: 84, y: 65))
                path.addQuadCurve(to: CGPoint(x: 96, y: 55), control: CGPoint(x: 93, y: 65))
                path.addLine(to: CGPoint(x: 132, y: 55))
                path.addLine(to: CGPoint(x: 128, y: 85))
                path.addQuadCurve(to: CGPoint(x: 118, y: 94), control: CGPoint(x: 127, y: 94))
                path.addLine(to: CGPoint(x: 26, y: 94))
                path.addQuadCurve(to: CGPoint(x: 16, y: 85), control: CGPoint(x: 17, y: 94))
                path.closeSubpath()
            }
            context.fill(front, with: .linearGradient(Gradient(colors: [green, Color(red: 0.19, green: 0.31, blue: 0.25)]),
                                                      startPoint: CGPoint(x: 72, y: 55), endPoint: CGPoint(x: 72, y: 94)))
        }
    }
}

private extension AIInboxRecord.Kind {
    var title: String {
        switch self {
        case .interpretation: "状态解读"
        case .decision: "问一问"
        case .metricsAnalysis: "数据分析"
        case .improvementPlan: "改进计划"
        }
    }
}

private struct InboxContentsView: View {
    let store: AssessmentStore
    @State private var kind: AIInboxRecord.Kind?
    @State private var starredOnly = false

    var body: some View {
        MetricsPage(store: store, title: "收纳内容") {
            ViewThatFits(in: .horizontal) {
                HStack { filters }
                VStack(alignment: .leading) { filters }
            }
            let records = store.aiInboxRecords.filter {
                (kind == nil || $0.kind == kind) && (!starredOnly || $0.isStarred)
            }
            if records.isEmpty {
                ContentUnavailableView(starredOnly ? "还没有收藏的记录" : "暂无记录", systemImage: "tray",
                                       description: Text("在今日页长按圆环，主动生成的 AI 结果会收在这里。"))
            } else {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(AIInboxRecord.Kind.allCases, id: \.self) { section in
                        let group = records.filter { $0.kind == section }
                        if !group.isEmpty {
                            Text(section.title).font(.headline).padding(.top, 6).accessibilityAddTraits(.isHeader)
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
        Picker("分区", selection: $kind) {
            Text("全部").tag(nil as AIInboxRecord.Kind?)
            ForEach(AIInboxRecord.Kind.allCases, id: \.self) { item in
                Text(item.title).tag(Optional(item))
            }
        }
        .pickerStyle(.menu)
        Toggle("仅看收藏", isOn: $starredOnly)
            .fixedSize(horizontal: true, vertical: false)
    }
}

private struct InboxRecordRow: View {
    let record: AIInboxRecord
    let star: () -> Void
    let delete: () -> Void
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var metadata: String {
        var parts: [String] = []
        if case .improvementPlan(let plan, let days) = record.payload {
            parts.append(plan.horizon == .shortTerm ? "短线恢复" : "长线规划")
            if let days { parts.append("近 \(days) 天") }
        }
        if let score = record.scoreAtCreation { parts.append("活力 \(score) 分") }
        parts.append(record.createdAt.formatted(date: .abbreviated, time: .shortened))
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
                            Text(record.title).font(.subheadline.weight(.semibold)).lineLimit(expanded ? nil : 2)
                            Text(metadata).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityValue(expanded ? "已展开" : "已折叠")
                Button(action: star) {
                    Image(systemName: record.isStarred ? "star.fill" : "star").frame(width: 44, height: 44)
                }
                .accessibilityLabel(record.isStarred ? "取消收藏" : "收藏")
            }
            if expanded {
                Divider()
                InboxPayloadView(payload: record.payload)
                Button(role: .destructive, action: delete) { Label("删除记录", systemImage: "trash") }
                    .font(.footnote)
            }
        }
        .buttonStyle(.plain)
        .metricCard()
    }
}

struct InboxPayloadView: View {
    let payload: AIInboxRecord.Payload

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch payload {
            case .interpretation(let advice):
                field("解读", advice.summary)
                lines("行动建议", advice.actionAdvice)
                lines("主要依据", advice.keyDrivers)
                if let insight = advice.mismatchInsight { field("体感与分数", insight) }
                if let tags = advice.extractedTags { field("自查标签", tags.joined(separator: " · ")) }
                field("数据可信度", advice.dataConfidenceNote)
                field("提醒", cautionTitle(advice.cautionLevel))
            case .decision(let question, let advice):
                field("提问", question)
                field("判断", advice.verdict.title)
                field("原因", advice.reason)
                field("建议", advice.suggestion)
                field("提醒", cautionTitle(advice.cautionLevel))
            case .metricsAnalysis(let result):
                field("总体概览", result.overview)
                field("表现较好的维度", result.strengths)
                field("需要关注的信号", result.signalsToWatch)
                field("数据完整度", result.completenessNote)
            case .improvementPlan(let plan, _):
                Text(plan.headline).font(.headline)
                field("当前依据", plan.diagnosis)
                lines("行动步骤", plan.actionSteps)
                field("观察重点", plan.focusNote)
                field("数据可信度", plan.confidenceNote)
                field("提醒", cautionTitle(plan.cautionLevel))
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
        case .normal: "按平常节奏"
        case .paceDown: "放缓节奏"
        case .restNow: "先休息"
        case .safetyAlert: "安全提示"
        }
    }
}

extension DecisionVerdict {
    var title: String {
        switch self {
        case .go: "放行"
        case .modify: "建议降强度"
        case .skip: "建议跳过"
        }
    }
}
