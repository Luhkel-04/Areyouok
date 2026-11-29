import Charts
import SwiftUI
import AreyouokCore

struct HistoryView: View {
    let store: AssessmentStore
    @State private var days = 7

    private var domain: ClosedRange<Date> {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let start = calendar.date(byAdding: .day, value: 1 - days, to: today) ?? today
        let end = calendar.date(byAdding: .day, value: 1, to: today) ?? Date()
        return start...end
    }

    private var values: [DailyAssessment] {
        store.daily.filter { domain.contains($0.date) }.sorted { $0.date < $1.date }
    }

    var body: some View {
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
                if values.isEmpty {
                    Text("有活力分后，这里会按天显示记录。")
                        .foregroundStyle(.secondary)
                } else {
                    Chart(values) { item in
                        BarMark(x: .value("日期", item.date, unit: .day),
                                y: .value("活力分", item.score), width: .ratio(0.58))
                            .foregroundStyle(Color(red: 0.19, green: 0.40, blue: 0.33))
                            .cornerRadius(4)
                            .accessibilityLabel(item.date.formatted(date: .abbreviated, time: .omitted))
                            .accessibilityValue("\(item.score) 分")
                    }
                    .chartXScale(domain: domain)
                    .chartYScale(domain: 0...100)
                    .chartXAxis {
                        AxisMarks(values: .stride(by: .day, count: days == 7 ? 2 : 4)) {
                            AxisGridLine()
                            AxisValueLabel(format: .dateTime.month(.defaultDigits).day())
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
            Section("自查记录") {
                if store.selfChecks.isEmpty {
                    Text("完成第一次即时自查后，记录会出现在这里。")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.selfChecks) { entry in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(entry.context.title) · \(entry.feeling.title)")
                            Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let score = entry.score { Text("\(score) 分").monospacedDigit() }
                        else { Text("数据不足").foregroundStyle(.secondary) }
                    }
                }
            }
            if store.historyIssue && store.mockProfile == nil {
                Section { Text("暂时无法访问本机记录。请解锁设备后重试。").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("趋势与记录")
        .navigationBarTitleDisplayMode(.inline)
    }
}
