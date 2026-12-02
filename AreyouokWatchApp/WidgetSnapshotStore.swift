import Foundation
import AreyouokCore

enum WidgetSnapshotStore {
    static let kind = "Vitality"
    static let group = "group.org.areyouok.app.watch"
    private static var file: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("vitality.json")
    }

    static func read() -> WidgetVitalitySnapshot? {
        guard let file, let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(WidgetVitalitySnapshot.self, from: data)
    }

    static func write(_ snapshot: WidgetVitalitySnapshot) throws {
        guard let file else { throw CocoaError(.fileNoSuchFile) }
        try JSONEncoder().encode(snapshot).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var url = file
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try url.setResourceValues(attributes)
    }
}
