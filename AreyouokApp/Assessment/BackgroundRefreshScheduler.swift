import BackgroundTasks
import UIKit

@MainActor
final class BackgroundRefreshScheduler: NSObject, UIApplicationDelegate {
    let assessment = AssessmentStore()
    private static let identifier = "org.areyouok.app.refresh"

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier, using: .main) { [weak self] task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in
                guard let self else { refreshTask.setTaskCompleted(success: false); return }
                self.run(refreshTask)
            }
        }
        assessment.startWatchSync()
        assessment.startObservingIfNeeded()
        return true
    }

    func schedule() {
        guard assessment.canRefreshInBackground else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: Self.identifier)
        request.earliestBeginDate = Date().addingTimeInterval(60 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // HealthKit observers and the next foreground activation can still refresh.
        }
    }

    private func run(_ refreshTask: BGAppRefreshTask) {
        schedule()
        var completed = false
        @MainActor func finish(_ success: Bool) {
            guard !completed else { return }
            completed = true
            refreshTask.expirationHandler = nil
            refreshTask.setTaskCompleted(success: success)
        }
        let work = Task {
            let read = await assessment.refreshInBackground()
            finish(read && !Task.isCancelled)
        }
        refreshTask.expirationHandler = {
            work.cancel()
            Task { @MainActor in finish(false) }
        }
    }
}
