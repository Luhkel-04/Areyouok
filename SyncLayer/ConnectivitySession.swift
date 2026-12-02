import Foundation
import WatchConnectivity
import AreyouokCore

/// WatchConnectivity owns the transport queue. The Watch store owns the outbox
/// until the phone confirms its protected history has been committed.
@MainActor
final class ConnectivitySession: NSObject, WCSessionDelegate {
    private var session: WCSession?
    private var sending: Set<UUID> = []
    var receive: (SyncPayload) -> Bool = { _ in false }
    var ready: () -> Void = {}

    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        self.session = session
        session.delegate = self
        session.activate()
    }

    private func packet(_ payload: SyncPayload) -> [String: Any]? {
        guard let data = try? JSONEncoder().encode(payload) else { return nil }
        return ["payload": data]
    }

    @discardableResult
    func publish(_ payload: SyncPayload) -> Bool {
        guard let session, session.activationState == .activated, let message = packet(payload) else { return false }
        #if os(iOS)
        guard session.isPaired, session.isWatchAppInstalled else { return false }
        #endif
        do {
            try session.updateApplicationContext(message)
            if session.isReachable { session.sendMessage(message, replyHandler: nil, errorHandler: { _ in }) }
            return true
        } catch { return false }
    }

    func readApplicationContext() {
        guard let session, session.activationState == .activated else { return }
        accept(session.receivedApplicationContext["payload"] as? Data, acknowledge: false)
    }

    func deliver(_ payload: SyncPayload) {
        guard let session, session.activationState == .activated, let message = packet(payload) else { return }
        guard session.isReachable else { enqueue(payload); return }
        let id = payload.stamp.eventID
        guard sending.insert(id).inserted else { return }
        session.sendMessage(message, replyHandler: { [weak self] reply in
            let data = reply["payload"] as? Data
            Task { @MainActor in
                guard let self else { return }
                self.sending.remove(id)
                if let receipt = Self.decode(data), case .receipt(let receivedID) = receipt.body, receivedID == id {
                    _ = self.receive(receipt)
                } else { self.enqueue(payload) }
            }
        }, errorHandler: { [weak self] _ in
            Task { @MainActor in
                self?.sending.remove(id)
                self?.enqueue(payload)
            }
        })
    }

    private func enqueue(_ payload: SyncPayload) {
        guard let session, session.activationState == .activated, let message = packet(payload),
              let bytes = message["payload"] as? Data else { return }
        guard !session.outstandingUserInfoTransfers.contains(where: { transfer in
            Self.decode(transfer.userInfo["payload"] as? Data)?.stamp.eventID == payload.stamp.eventID
        }) else { return }
        session.transferUserInfo(["payload": bytes])
    }

    private static func decode(_ data: Data?) -> SyncPayload? {
        guard let data, data.count <= 16_384,
              let payload = try? JSONDecoder().decode(SyncPayload.self, from: data),
              payload.stamp.timestamp <= Date().addingTimeInterval(60) else { return nil }
        return payload
    }

    private func accept(_ data: Data?, acknowledge: Bool, reply: (([String: Any]) -> Void)? = nil) {
        guard let payload = Self.decode(data), receive(payload) else { reply?([:]); return }
        switch payload.body {
        case .quickCheck, .selfCheck:
            let receipt = SyncPayload(.receipt(payload.stamp.eventID))
            if let reply { reply(packet(receipt) ?? [:]) }
            else if acknowledge { enqueue(receipt) }
        default: reply?([:])
        }
    }

    func drainBackgroundDelivery() async {
        guard let session else { return }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while !Task.isCancelled && clock.now < deadline {
            if session.activationState == .activated && !session.hasContentPending { break }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        readApplicationContext()
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        guard state == .activated else { return }
        let data = session.receivedApplicationContext["payload"] as? Data
        Task { @MainActor in
            accept(data, acknowledge: false)
            ready()
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in ready() }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        let data = context["payload"] as? Data
        Task { @MainActor in accept(data, acknowledge: false) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let data = message["payload"] as? Data
        Task { @MainActor in accept(data, acknowledge: false) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        let data = message["payload"] as? Data
        Task { @MainActor in accept(data, acknowledge: true, reply: replyHandler) }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        let data = userInfo["payload"] as? Data
        Task { @MainActor in accept(data, acknowledge: true) }
    }

    #if os(iOS)
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in ready() }
    }
    #endif
}
