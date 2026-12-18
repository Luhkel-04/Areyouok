import Foundation

public enum AppLanguage: String, Codable, CaseIterable, Sendable {
    case zhHans = "zh-Hans"
    case en

    public var locale: Locale { Locale(identifier: rawValue) }

    /// Select the resource bundle explicitly so an in-app choice also applies outside SwiftUI.
    private func lookup(_ key: String, in bundle: Bundle, arguments: [CVarArg]) -> String {
        let url = bundle.url(forResource: rawValue, withExtension: "lproj")
            ?? bundle.url(forResource: rawValue.lowercased(), withExtension: "lproj")
        let localized = url.flatMap(Bundle.init(url:))?.localizedString(forKey: key, value: key, table: nil) ?? key
        return arguments.isEmpty ? localized : String(format: localized, locale: locale, arguments: arguments)
    }

    public func text(_ key: String, _ arguments: Any...) -> String {
        lookup(key, in: .module, arguments: arguments.map { String(describing: $0) })
    }

    public func ui(_ key: String, _ arguments: Any...) -> String {
        lookup(key, in: .main, arguments: arguments.map { String(describing: $0) })
    }

    /// Validate model prose, excluding protocol tokens and user-authored inputs.
    func accepts(prose: [String]) -> Bool {
        prose.allSatisfy { field in
            let hasHan = field.range(of: #"\p{Han}"#, options: .regularExpression) != nil
            switch self {
            case .en: return !hasHan && field.range(of: "[A-Za-z]", options: .regularExpression) != nil
            case .zhHans: return hasHan
            }
        }
    }
}
