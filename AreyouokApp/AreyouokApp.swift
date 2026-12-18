import SwiftUI
import UIKit
import AreyouokCore

@main
struct AreyouokApp: App {
    @UIApplicationDelegateAdaptor(BackgroundRefreshScheduler.self) private var refresh
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootTabView(store: refresh.assessment)
                .environment(\.appLanguage, refresh.assessment.language)
                .environment(\.locale, refresh.assessment.language.locale)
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

extension EnvironmentValues {
    @Entry var appLanguage: AppLanguage = .zhHans
}
