import Foundation

public enum HeartbeatRMSSD {
    public struct Beat: Sendable {
        public let date: Date
        public let precededByGap: Bool

        public init(at date: Date, precededByGap: Bool) {
            self.date = date
            self.precededByGap = precededByGap
        }
    }

    /// Compute only true differences of consecutive valid RR intervals. Pool their squares into
    /// five-minute estimates; a gap invalidates the crossing RR, not the surrounding recording.
    public static func segments(_ beats: [Beat], in window: DateInterval, wake: Date) -> [MetricSample] {
        struct Differences {
            var sumOfSquares = 0.0
            var count = 0
            var latest: Date
        }
        var groups: [Int: Differences] = [:]
        var previousBeat: Date?
        var previousRR: Double?
        for beat in beats {
            guard window.start <= beat.date && beat.date < window.end else {
                previousBeat = nil
                previousRR = nil
                continue
            }
            defer { previousBeat = beat.date }
            guard let previousBeat, !beat.precededByGap else {
                previousRR = nil
                continue
            }
            let rr = beat.date.timeIntervalSince(previousBeat) * 1000
            guard (300...2000).contains(rr) else {
                previousRR = nil
                continue
            }
            defer { previousRR = rr }
            guard let previousRR else { continue }
            let difference = rr - previousRR
            guard abs(difference) <= 0.5 * min(rr, previousRR) else { continue }
            let slot = hrvWindow(containing: beat.date)
            var group = groups[slot] ?? Differences(latest: beat.date)
            group.sumOfSquares += difference * difference
            group.count += 1
            group.latest = max(group.latest, beat.date)
            groups[slot] = group
        }
        return groups.values.compactMap { group in
            let value = sqrt(group.sumOfSquares / Double(group.count))
            guard Metric.hrvRMSSD.accepts(value) else { return nil }
            return MetricSample(.hrvRMSSD, value, at: group.latest, period: .night, referenceDate: wake)
        }.sorted(by: MetricSample.earlier)
    }
}
