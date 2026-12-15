import AppKit
import Carbon
import TaboraInstallKit

enum LaunchGate {
    static func isLoginLaunch(_ event: NSAppleEventDescriptor?) -> Bool {
        event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    static func language() -> AppLanguage {
        AppLanguage.preferred(stored: UserDefaults.standard.string(forKey: AppLanguage.defaultsKey),
                              system: Locale.preferredLanguages)
    }

    @MainActor static func warn(_ key: String) {
        let alert = NSAlert()
        alert.messageText = L10n.text(key, language: language())
        alert.runModal()
    }

    @discardableResult @MainActor static func ask(_ key: String, action: String? = nil) -> Bool {
        let lang = language()
        let alert = NSAlert()
        alert.messageText = L10n.text(key, language: lang)
        if let action { alert.addButton(withTitle: L10n.text(action, language: lang)) }
        let cancel = alert.addButton(
            withTitle: L10n.text(action == nil ? "menu.quit" : "cleanup.cancel", language: lang))
        cancel.keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn && action != nil
    }

    @MainActor static func acquire(domain: String, automatic: Bool) throws -> SessionLock? {
        // The first lock owner wins, even when both login items start in the same tick.
        var lock: SessionLock?
        do { lock = try SessionLock("running.lock") } catch InstallError.busy { if automatic { return nil } }
        let others = InstallationLifecycle.domains.flatMap {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0)
        }.filter { !$0.isTerminated && $0.processIdentifier != getpid() }
        // New copies waiting for this lock must not make both contenders lose.
        if let lock,
            !others.contains(where: {
                guard let url = $0.bundleURL, let info = Bundle(url: url)?.infoDictionary else { return true }
                return info["TaboraGeneration"] == nil
            })
        {
            return lock
        }
        guard !automatic, others.count == 1, let other = others.first,
            other.bundleIdentifier != domain, let app = other.bundleURL,
            other.executableURL?.lastPathComponent == "Tabora",
            LocalFiles.installed(app) || other.bundleIdentifier == Product.community,
            ask(
                domain == Product.official ? "launch.communityRunning" : "launch.officialRunning",
                action: "launch.switch")
        else { return nil }
        guard other.terminate() else { throw InstallError.busy }
        let limit = ProcessInfo.processInfo.systemUptime + 6
        while !other.isTerminated, ProcessInfo.processInfo.systemUptime < limit {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        }
        guard other.isTerminated else { throw InstallError.busy }
        if let lock { return lock }
        return try SessionLock("running.lock")
    }
}
