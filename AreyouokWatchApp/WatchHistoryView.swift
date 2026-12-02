import Charts
import SwiftUI
import AreyouokCore

struct WatchHistoryView: View {
    let store: WatchAssessmentStore
    let openHistory: () -> Void

    var body: some View {
        let history = store.recentHistory
        let showsReview = history.review != nil && store.snapshot.feeling != .unwell
        let showsDetails = showsReview || history.checks.count > 1
        ViewThatFits(in: .vertical) {
            VStack(spacing: 5) {
                trend(history.daily, compact: false)
                recentCheck(history.checks.first)
                if showsDetails {
                    Button(showsReview ? "查看记录与复盘" : "查看自查记录", action: openHistory)
                        .buttonStyle(WatchPrimaryButtonStyle())
                }
            }
            VStack(spacing: 4) {
                trend(history.daily, compact: true)
                if showsDetails {
                    Button(action: openHistory) {
                        HStack(spacing: 4) {
                            if let first = history.checks.first {
                                WatchCheckRow(record: first, compact: true)
                            } else {
                                Text("查看复盘").font(.caption2)
                                Spacer(minLength: 0)
                            }
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .accessibilityHidden(true)
                        }
                        .watchCard()
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(showsReview ? "查看记录与复盘" : "查看自查记录")
                } else {
                    recentCheck(history.checks.first)
                }
            }
        }
        .padding(.horizontal, 10)
    }

    @ViewBuilder
    private func trend(_ rows: [SyncedDailyScore], compact: Bool) -> some View {
        Text("7 天活力趋势").font(compact ? .footnote.weight(.semibold) : .headline)
        if rows.isEmpty {
            Text("有活力分后，这里会显示趋势。").font(.caption2).watchCard()
        } else {
            chart(rows).frame(height: compact ? 66 : 72)
        }
    }

    @ViewBuilder
    private func recentCheck(_ record: SyncedCheckRecord?) -> some View {
        if let record {
            WatchCheckRow(record: record).watchCard()
        } else {
            Text("还没有体感自查").font(.caption2)
        }
    }

    private func chart(_ rows: [SyncedDailyScore]) -> some View {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let dates = (-6...0).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
        let dayLabels = dates.map { calendar.component(.day, from: $0).formatted() }
        let ink = WatchAppearance.ink(store.snapshot.score)
        return Chart(rows) { row in
            if let index = dates.firstIndex(of: calendar.startOfDay(for: row.date)) {
                BarMark(x: .value("日期", dayLabels[index]),
                        y: .value("活力分", row.score), width: .ratio(0.65))
                    .foregroundStyle(WatchAppearance.accent(row.score))
                    .cornerRadius(3)
                    .accessibilityLabel(row.date.formatted(date: .abbreviated, time: .omitted))
                    .accessibilityValue("\(row.score) 分")
                    .annotation(position: .top, alignment: .center, spacing: 2) {
                        Text(row.score, format: .number)
                            .font(.system(size: 9, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(ink)
                            .accessibilityHidden(true)
                    }
            }
        }
        .chartXScale(domain: dayLabels)
        .chartYScale(domain: 0...118, range: .plotDimension(endPadding: 6))
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let plotFrame = proxy.plotFrame {
                    let plot = geometry[plotFrame]
                    ForEach(dayLabels, id: \.self) { day in
                        if let x = proxy.position(forX: day) {
                            Text(day)
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(ink)
                                .position(x: plot.minX + x, y: plot.maxY + 8)
                        }
                    }
                }
            }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
        }
        .padding(.bottom, 15)
    }
}

struct WatchHistoryDetail: View {
    let store: WatchAssessmentStore

    var body: some View {
        let history = store.recentHistory
        ScrollView {
            VStack(spacing: 6) {
                if store.snapshot.feeling != .unwell, let review = history.review {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(review.headline).font(.footnote.bold())
                        Text(review.weeklyAdvice).font(.caption2)
                    }
                    .watchCard()
                }
                ForEach(history.checks) { WatchCheckRow(record: $0).watchCard() }
            }
            .padding(.horizontal, 8)
        }
        .watchNavigationBackground(score: store.snapshot.score)
        .navigationTitle("近期记录")
    }
}

private struct WatchCheckRow: View {
    let record: SyncedCheckRecord
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 3) {
                Text(record.context.watchLabel)
                Text(record.feeling.watchLabel).bold()
                    .minimumScaleFactor(compact ? 0.8 : 1)
                Spacer(minLength: 0)
                if let score = record.score { Text("\(score) 分").monospacedDigit() }
            }
            if compact {
                Text(record.date, format: .dateTime.month(.defaultDigits).day().hour().minute())
            } else {
                Text(record.date.formatted(date: .abbreviated, time: .shortened))
            }
            if !record.tags.isEmpty { Text(record.tags.joined(separator: " · ")).lineLimit(1) }
        }
        .font(.caption2)
        .lineLimit(compact ? 1 : nil)
        .accessibilityElement(children: .combine)
    }
}
