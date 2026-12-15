import Foundation

public enum DistributionLanguage: String, Sendable, CaseIterable, Codable {
    case japanese = "ja"
    case english = "en"
    case korean = "ko"
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"

    public static let defaultsKey = "appLanguage"

    public static func initialLanguage(from identifier: String?) -> DistributionLanguage {
        guard let identifier else { return .japanese }
        let normalized = identifier.replacingOccurrences(of: "_", with: "-")
            .lowercased()

        if normalized == "ja" || normalized.hasPrefix("ja-") {
            return .japanese
        }
        if normalized == "en" || normalized.hasPrefix("en-") {
            return .english
        }
        if normalized == "ko" || normalized.hasPrefix("ko-") {
            return .korean
        }
        if normalized.contains("hant")
            || normalized.hasPrefix("zh-tw")
            || normalized.hasPrefix("zh-hk")
            || normalized.hasPrefix("zh-mo") {
            return .traditionalChinese
        }
        if normalized == "zh"
            || normalized.contains("hans")
            || normalized.hasPrefix("zh-cn")
            || normalized.hasPrefix("zh-sg") {
            return .simplifiedChinese
        }
        return .japanese
    }

    // A hint for the setup UI only. Never pass a defaults override to macOS.
    public var setupArgument: String { "tabora-setup-language=" + rawValue }
    public static func hint(in arguments: [String]) -> Self? {
        allCases.first { arguments.contains($0.setupArgument) }
    }

    public static func preferred(stored: String?, system: [String]) -> Self {
        if let stored { return Self(rawValue: stored) ?? .japanese }
        return initialLanguage(from: system.first)
    }

    public func resource(in bundle: Bundle) -> Bundle? {
        guard let url = bundle.resourceURL?.appendingPathComponent(rawValue + ".lproj") else { return nil }
        return Bundle(url: url)
    }
}
