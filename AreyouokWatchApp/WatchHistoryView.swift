import Charts
import SwiftUI
import AreyouokCore

struct WatchHistoryView: View {
    let store: WatchAssessmentStore
    let openHistory: () -> Void

    var body: some View {
        let history = store.recentHistory
        VStack(spacing: 5) {
            Text("7 天活力趋势").font(.headline)
            if history.daily.isEmpty {
                Text("有活力分后，这里会显示趋势。").font(.caption2).watchCard()
            } else {
                chart(history.daily).frame(height: 56)
            }
            if let first = history.checks.first {
                WatchCheckRow(record: first).watchCard()
            } else {
                Text("还没有体感自查").font(.caption2)
            }
            let showsReview = history.review != nil && store.snapshot.feeling != .unwell
            if showsReview || history.checks.count > 1 {
                Button(showsReview ? "查看记录与复盘" : "查看自查记录", action: openHistory)
                    .buttonStyle(WatchPrimaryButtonStyle())
            }
        }
        .padding(.horizontal, 10)
    }

    private func chart(_ rows: [SyncedDailyScore]) -> some View {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let first = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        let end = calendar.date(byAdding: .day, value: 1, to: today) ?? today
        return Chart(rows) { row in
            BarMark(x: .value("日期", row.date, unit: .day),
                    y: .value("活力分", row.score), width: .ratio(0.65))
                .foregroundStyle(WatchAppearance.accent(row.score))
                .cornerRadius(3)
                .accessibilityLabel(row.date.formatted(date: .abbreviated, time: .omitted))
                .accessibilityValue("\(row.score) 分")
        }
        .chartXScale(domain: first...end)
        .chartYScale(domain: 0...100)
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: 2)) {
                AxisValueLabel(format: .dateTime.day()).foregroundStyle(.black)
            }
        }
        .chartYAxis(.hidden)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 3) {
                Text(record.context.watchLabel)
                Text(record.feeling.watchLabel).bold()
                Spacer(minLength: 0)
                if let score = record.score { Text("\(score) 分").monospacedDigit() }
            }
            Text(record.date.formatted(date: .abbreviated, time: .shortened))
            if !record.tags.isEmpty { Text(record.tags.joined(separator: " · ")).lineLimit(1) }
        }
        .font(.caption2)
        .accessibilityElement(children: .combine)
    }
}
