import SwiftUI
import UIKit

@main
struct AreyouokApp: App {
    @UIApplicationDelegateAdaptor(BackgroundRefreshScheduler.self) private var refresh
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            DashboardView(store: refresh.assessment)
                .task(id: scenePhase) {
                    if scenePhase == .active {
                        refresh.assessment.startObservingIfNeeded()
                        await refresh.assessment.refreshForeground()
                        while !Task.isCancelled {
                            do {
                                try await Task.sleep(for: .seconds(60))
                            } catch {
                                return
                            }
                            refresh.assessment.updateFreshness()
                        }
                    } else if scenePhase == .background {
                        refresh.schedule()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                    Task { await refresh.assessment.refreshForeground() }
                }
        }
    }
}
