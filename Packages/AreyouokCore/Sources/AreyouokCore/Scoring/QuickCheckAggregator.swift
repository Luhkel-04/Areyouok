import Foundation

public enum QuickCheckAggregator {
    public static func summarize(_ readings: [(at: Date, bpm: Double)], in window: DateInterval) -> QuickCheckSummary? {
        let valid = readings.filter { window.contains($0.at) && Metric.heartRate.accepts($0.bpm) }
        let groups = Dictionary(grouping: valid, by: \.at)
        let points = groups.map { (at: $0.key, bpm: median($0.value.map(\.bpm))) }.sorted { $0.at < $1.at }
        guard points.count >= 3, window.duration > 0 else { return nil }

        // Compare with the two nearest other points. Only reject an excursion when
        // both neighbours agree. This retains ramps and sustained changes.
        let clean = points.enumerated().compactMap { index, point -> (at: Date, bpm: Double)? in
            let neighbours: (Int, Int)
            switch index {
            case 0: neighbours = (1, 2)
            case points.count - 1: neighbours = (index - 2, index - 1)
            default: neighbours = (index - 1, index + 1)
            }
            let a = points[neighbours.0].bpm, b = points[neighbours.1].bpm
            let center = (a + b) / 2
            let threshold = max(20, center * 0.30)
            let isolated = abs(a - b) < threshold / 2 && abs(point.bpm - center) > threshold
            return isolated ? nil : point
        }
        guard clean.count >= 3, let first = clean.first, let last = clean.last,
              last.at.timeIntervalSince(first.at) >= window.duration / 2 else { return nil }
        let values = clean.map(\.bpm)
        guard let peak = values.max() else { return nil }
        let mean = min(peak, values.reduce(0, +) / Double(values.count))
        let variance = values.reduce(0) { $0 + pow($1 - mean, 2) } / Double(values.count)
        let edgeCount = max(1, values.count / 3)
        let change = median(Array(values.suffix(edgeCount))) - median(Array(values.prefix(edgeCount)))
        return QuickCheckSummary(at: last.at, meanBPM: mean, peakBPM: peak,
                                 standardDeviationBPM: sqrt(variance), changeBPM: change)
    }
}
