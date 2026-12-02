import Foundation

/// Delegate callbacks and cancellation must refer to the attempt that owns the builder.
public struct QuickCheckLifecycle: Sendable {
    public enum Phase: Sendable { case idle, preparing, running, finishing, cancelling, completed, failed }
    public private(set) var phase: Phase = .idle
    public private(set) var id: UUID?

    public init() {}

    public mutating func begin() -> UUID? {
        guard id == nil else { return nil }
        let next = UUID()
        id = next
        phase = .preparing
        return next
    }

    public mutating func run(_ attempt: UUID) -> Bool {
        guard id == attempt, phase == .preparing else { return false }
        phase = .running
        return true
    }

    public mutating func stop(_ attempt: UUID, cancelled: Bool) -> Bool {
        guard id == attempt else { return false }
        if cancelled {
            guard phase == .preparing || phase == .running || phase == .finishing else { return false }
            phase = .cancelling
        } else {
            guard phase == .running else { return false }
            phase = .finishing
        }
        return true
    }

    public mutating func released(_ attempt: UUID, failed: Bool) {
        guard id == attempt, phase == .finishing || phase == .cancelling else { return }
        phase = failed ? .failed : (phase == .finishing ? .completed : .idle)
        id = nil
    }
}
