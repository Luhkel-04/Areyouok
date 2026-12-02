import SwiftUI
import WatchKit

@MainActor
final class WatchAppDelegate: NSObject, WKApplicationDelegate {
    let store = WatchAssessmentStore()
    let detector = QuickCheckSession()

    func handleActiveWorkoutRecovery() {
        Task { await detector.recover() }
    }
}

@main
struct AreyouokWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchAppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            WatchDashboardView(store: delegate.store, detector: delegate.detector)
                .onChange(of: phase) { _, new in
                    if new == .background { delegate.detector.cancel() }
                }
                .task(id: phase) {
                    guard phase == .active else { return }
                    await delegate.store.refresh()
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(60)) } catch { return }
                        await delegate.store.refreshIfDue()
                    }
                }
        }
        .backgroundTask(.watchConnectivity) {
            await delegate.store.connection.drainBackgroundDelivery()
        }
    }
}
