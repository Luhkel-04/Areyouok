import SwiftUI
import WatchKit
import AreyouokCore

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
            WatchPages(store: delegate.store, detector: delegate.detector)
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

private struct WatchPages: View {
    private enum Page: Hashable { case today, advisor, history }
    private enum Sheet: String, Identifiable {
        case check, detection, advice, history
        var id: Self { self }
    }

    let store: WatchAssessmentStore
    let detector: QuickCheckSession
    @State private var selectedTab = Page.today
    @State private var sheet: Sheet?

    var body: some View {
        TabView(selection: $selectedTab) {
            WatchDashboardView(store: store) { sheet = .check }
                .watchPageBackground(score: store.snapshot.score)
                .tag(Page.today)
            WatchAdvisorView(store: store, openCheck: { sheet = .check },
                             openDetection: { sheet = .detection }, openAdvice: { sheet = .advice })
                .watchPageBackground(score: store.snapshot.score)
                .tag(Page.advisor)
            WatchHistoryView(store: store, openHistory: { sheet = .history })
                .watchPageBackground(score: store.snapshot.score)
                .tag(Page.history)
        }
        .tabViewStyle(.verticalPage)
        .background { WatchVitalityBackground(score: store.snapshot.score) }
        .sheet(item: $sheet) { item in
            NavigationStack {
                switch item {
                case .check: WatchSelfCheckView(store: store)
                case .detection: QuickCheckView(session: detector, store: store)
                case .advice: WatchAdviceDetail(store: store)
                case .history: WatchHistoryDetail(store: store)
                }
            }
        }
        .onChange(of: store.snapshot.feeling) { _, feeling in
            if feeling == .unwell {
                detector.cancel()
                sheet = nil
                selectedTab = .today
            }
        }
    }
}
