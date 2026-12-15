import Foundation
import TaboraInstallKit

typealias AppLanguage = DistributionLanguage

extension DistributionLanguage {
    var localeIdentifier: String { rawValue }

    var displayName: String {
        L10n.text("language.name.\(rawValue)", language: self)
    }

    static func selected(
        defaults: UserDefaults = .standard,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> AppLanguage {
        let language = preferred(stored: defaults.string(forKey: defaultsKey), system: preferredLanguages)
        persist(language, defaults: defaults)
        return language
    }

    static func persist(_ language: AppLanguage, defaults: UserDefaults = .standard) {
        defaults.set(language.rawValue, forKey: defaultsKey)
        defaults.set([language.rawValue], forKey: "AppleLanguages")
    }
}

private final class LocalizationLanguageState: @unchecked Sendable {
    // The only mutable field is protected for both readers and writers.
    private let lock = NSLock()
    private var value = AppLanguage.selected()
    func get() -> AppLanguage { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ language: AppLanguage) { lock.lock(); defer { lock.unlock() }; value = language }
}

enum WindowControlPermissionText {
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

    static func nameKey(for version: OperatingSystemVersion) -> String {
        if version.majorVersion < 27 { return "guide.access" }
        if version.majorVersion == 27 && version.minorVersion < 3 { return "guide.device" }
        return "guide.override"
    }

    static var gestureUnavailable: String {
        switch nameKey(for: ProcessInfo.processInfo.operatingSystemVersion) {
        case "guide.access": return "settings.gesture.unavailable"
        case "guide.device": return "settings.gesture.unavailable.device_control"
        default: return "guide.gesture_error"
        }
    }
}

enum L10n {
    private static let languageState = LocalizationLanguageState()
    static var language: AppLanguage {
        get { languageState.get() }
        set { languageState.set(newValue) }
    }

    static func text(
        _ key: String,
        language: AppLanguage = L10n.language
    ) -> String {
        let localized = bundle(for: language).localizedString(
            forKey: key,
            value: key,
            table: nil
        )
        guard localized == key, language != .japanese else { return localized }
        return bundle(for: .japanese).localizedString(
            forKey: key,
            value: key,
            table: nil
        )
    }

    static func format(
        _ key: String,
        _ arguments: CVarArg...,
        language: AppLanguage = L10n.language
    ) -> String {
        String(
            format: text(key, language: language),
            locale: Locale(identifier: language.localeIdentifier),
            arguments: arguments
        )
    }

    private static func bundle(for language: AppLanguage) -> Bundle {
        let directory = "\(language.rawValue).lproj"
        if let url = Bundle.main.resourceURL?.appendingPathComponent(directory),
           let bundle = Bundle(url: url) {
            return bundle
        }
        if let url = Bundle.module.resourceURL?.appendingPathComponent(directory),
           let bundle = Bundle(url: url) {
            return bundle
        }
        return Bundle.main
    }
}

/// Keep the visible pane name, list and sequence together. The deep link still
/// uses Privacy_Accessibility even when the visible name changes.
struct PermissionInstructions {
    let paneKey: String
    let addKey: String
    let steps: [String]
    let noteKey: String
    let listHint: String?
    let scopeHint: String?

    init(control: Bool, upgrading: Bool, version: OperatingSystemVersion) {
        let twoLists = !control && version.majorVersion >= 14
        paneKey = control ? WindowControlPermissionText.nameKey(for: version)
            : twoLists ? "guide.recording" : "guide.recordingLegacy"
        let scoped = paneKey == "guide.override"
        addKey = scoped ? "guide.chooseApp" : upgrading ? "upgrade.add" : "guide.add"
        listHint = twoLists ? "guide.screenList" : nil
        scopeHint = scoped ? "guide.scope" : nil
        let permission = scoped ? "guide.target" : "guide.enable"
        steps = upgrading ? ["upgrade.remove", addKey, permission] : ["guide.allow", permission]
        noteKey = control ? "guide.auth" : "guide.relaunch"
    }
}
