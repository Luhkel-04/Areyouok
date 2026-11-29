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

    /// Call once per HealthKit series and disjoint asleep interval. Never connect separate recordings.
    public static func segments(_ beats: [Beat], in window: DateInterval, wake: Date) -> [MetricSample] {
        struct Interval {
            let ms: Double
            let end: Date
        }
        var output: [MetricSample] = []
        var run: [Interval] = []
        func scoreRun() {
            var valid: [Interval] = []
            func finish() {
                guard valid.count >= 16, let first = valid.first, let last = valid.last,
                      last.end.timeIntervalSince(first.end) + first.ms / 1000 >= 30 else { return }
                let squares = zip(valid, valid.dropFirst()).reduce(0.0) { sum, pair in
                    let difference = pair.1.ms - pair.0.ms
                    return sum + difference * difference
                }
                let value = sqrt(squares / Double(valid.count - 1))
                if Metric.hrvRMSSD.accepts(value) {
                    output.append(MetricSample(.hrvRMSSD, value, at: last.end, period: .night, referenceDate: wake))
                }
            }
            for i in run.indices {
                let neighbors = run[max(0, i - 2)...min(run.count - 1, i + 2)]
                let local = median(neighbors.map(\.ms))
                if abs(run[i].ms - local) > 0.30 * local {
                    finish()
                    valid.removeAll(keepingCapacity: true)
                } else {
                    // A sustained step may agree with its own neighborhood. Exclude the step's difference.
                    if let previous = valid.last, abs(run[i].ms - previous.ms) > 0.30 * local {
                        finish()
                        valid.removeAll(keepingCapacity: true)
                    }
                    valid.append(run[i])
                }
            }
            finish()
            run.removeAll(keepingCapacity: true)
        }
        var previous: Date?
        for beat in beats {
            guard beat.date >= window.start && beat.date <= window.end else {
                scoreRun()
                previous = nil
                continue
            }
            if let previous {
                let ms = beat.date.timeIntervalSince(previous) * 1000
                if !beat.precededByGap, (300...2000).contains(ms) {
                    run.append(Interval(ms: ms, end: beat.date))
                } else {
                    scoreRun()
                }
            }
            previous = beat.date
        }
        scoreRun()
        return output
    }
}
