import Charts
import SwiftUI
import AreyouokCore

struct HistoryView: View {
    let store: AssessmentStore
    @State private var days = 7
    @State private var selectedCheck: SelfCheckRecord?

    var body: some View {
        let window = store.trendWindow(days: days)
        List {
            if let profile = store.mockProfile {
                Section { Label("模拟数据 · \(profile.title)", systemImage: "testtube.2") }
            }
            Section {
                Picker("趋势范围", selection: $days) {
                    Text("7 天").tag(7)
                    Text("14 天").tag(14)
                }
                .pickerStyle(.segmented)
                if window.records.isEmpty {
                    Text("有活力分后，这里会按天显示记录。")
                        .foregroundStyle(.secondary)
                } else {
                    Chart(window.records) { item in
                        let accent = OKLCHColorInterpolator.accentColor(for: Double(item.score))
                        BarMark(x: .value("日期", item.date, unit: .day),
                                y: .value("活力分", item.score), width: .ratio(0.58))
                            .foregroundStyle(Color(red: accent.red, green: accent.green, blue: accent.blue))
                            .cornerRadius(4)
                            .accessibilityLabel(item.date.formatted(date: .abbreviated, time: .omitted))
                            .accessibilityValue("\(item.score) 分")
                    }
                    .chartXScale(domain: window.domain)
                    .chartYScale(domain: 0...100)
                    .chartXAxis {
                        if days == 7 {
                            AxisMarks(values: weekTickDates(startingAt: window.domain.lowerBound)) {
                                AxisGridLine()
                                AxisValueLabel(format: .dateTime.month(.defaultDigits).day(),
                                               centered: false, anchor: .top, orientation: .horizontal)
                                    .font(.caption2.monospacedDigit())
                            }
                        } else {
                            AxisMarks(values: .stride(by: .day, count: 4)) {
                                AxisGridLine()
                                AxisValueLabel(format: .dateTime.month(.defaultDigits).day())
                            }
                        }
                    }
                    .chartYAxis { AxisMarks(values: [0, 25, 50, 75, 100]) }
                    .frame(height: 180)
                    .padding(.vertical, 8)
                }
            } header: {
                Text("活力趋势")
            } footer: {
                Text("每天保留当天最近一次读到的有效活力分。")
            }
            trendReviewSection(window)
            Section("自查记录") {
                if store.selfChecks.isEmpty {
                    Text("完成第一次即时自查后，记录会出现在这里。")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.selfChecks) { entry in
                    if entry.note != nil || entry.context.normalizedCustomContext(entry.customContext) != nil {
                        Button {
                            selectedCheck = entry
                        } label: {
                            HStack {
                                checkRow(entry)
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("查看自查详情")
                    } else {
                        checkRow(entry)
                    }
                }
            }
            if store.historyIssue && store.mockProfile == nil {
                Section { Text("暂时无法访问本机记录。请解锁设备后重试。").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("趋势与记录")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $selectedCheck) { selected in
            let entry = store.selfChecks.first(where: { $0.id == selected.id }) ?? selected
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        checkRow(entry)
                        if let note = entry.note {
                            Text(note).textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(24)
                }
                .navigationTitle(entry.note == nil ? "自查详情" : "随口记")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("关闭") { selectedCheck = nil }
                    }
                }
            }
        }
    }

    private func weekTickDates(startingAt start: Date) -> [Date] {
        let calendar = Calendar.current
        return (0..<7).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: start),
                  let day = calendar.dateInterval(of: .day, for: date) else { return nil }
            return day.start.addingTimeInterval(day.duration / 2)
        }
    }

    private func trendReviewSection(_ window: TrendReviewWindow) -> some View {
        let review = store.cachedTrendReview(for: days)
        let status = store.trendReviewStatus(for: days)
        return Section("近期模式复盘") {
            if let review {
                VStack(alignment: .leading, spacing: 8) {
                    Text(review.insight.headline).font(.headline)
                    Text(review.insight.patternSummary)
                    Text(review.insight.weeklyAdvice).fontWeight(.medium)
                    Text(review.insight.confidenceNote).font(.footnote).foregroundStyle(.secondary)
                    Text("生成于 \(review.generatedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let latest = window.records.last?.date, latest > review.latestDailyDate {
                        Text("有更新的日级记录。").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            if let alert = SafetyGuardrail.alert(for: store.snapshot.feeling) {
                Text(alert.headline).font(.subheadline).foregroundStyle(.secondary)
            } else if window.records.count < TrendSummary.minimumDays {
                Text("累计满 3 天记录后，可生成跨天状态复盘")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if let message = store.trendReviewUnavailableMessage {
                Text(message).font(.subheadline).foregroundStyle(.secondary)
            } else {
                switch status {
                case .loading:
                    ProgressView("正在生成 \(days) 天状态复盘…").font(.subheadline)
                case .idle, .failed:
                    if case .failed(let message) = status {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                    }
                    Button(review == nil ? "生成 \(days) 天状态复盘" : "重新生成") {
                        store.generateTrendReview(days: days)
                    }
                }
            }
        }
    }

    private func checkRow(_ entry: SelfCheckRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    let activity = entry.context.normalizedCustomContext(entry.customContext) ?? entry.context.title
                    Text("\(activity) · \(entry.feeling.title)")
                    Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let score = entry.score { Text("\(score) 分").monospacedDigit() }
                else { Text("数据不足").foregroundStyle(.secondary) }
            }
            if let tags = entry.tags, !tags.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { tagPills(tags) }
                    VStack(alignment: .leading, spacing: 6) { tagPills(tags) }
                }
            }
        }
    }

    private func tagPills(_ tags: [String]) -> some View {
        ForEach(Array(tags.enumerated()), id: \.offset) { _, tag in
            Text(tag)
                .font(.caption)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(.quaternary, in: Capsule())
        }
    }
}
