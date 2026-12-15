import AppKit
import Darwin
import ServiceManagement

enum AppRemovalChoice: Int, CaseIterable {
    case obsolete, settings, constraints, ratios, everything
    var title: String {
        L10n.text(["cleanup.obsolete", "cleanup.settings", "cleanup.records", "cleanup.ratios", "cleanup.all"][rawValue])
    }
}

// Extend these lists when an update retires a saved setting.
enum ObsoleteSettings {
    static let appRecordKeys: Set<String> = ["recordingPermission"]
    static let preferenceKeys: Set<String> = []

    static func removePreferences(keys: Set<String>, defaults: UserDefaults, domain: String) throws {
        guard !keys.isEmpty, let stored = defaults.persistentDomain(forName: domain) else { return }
        let present = keys.intersection(stored.keys)
        guard !present.isEmpty else { return }
        for key in present { defaults.removeObject(forKey: key) }
        guard defaults.synchronize() else { throw AppRemovalError.operation(domain, EIO) }
    }
}

enum AppRemovalError: Error, LocalizedError {
    case unsafeTarget(String)
    case operation(String, Int32)
    case loginItem(Error)
    var errorDescription: String? {
        switch self {
        case .loginItem(let cause): return L10n.text("cleanup.login_error") + "\n" + cause.localizedDescription
        case .unsafeTarget(let path): return L10n.format("cleanup.unsafe_target", path)
        case .operation(let path, let code): return L10n.format("cleanup.operation_error", path, Int(code))
        }
    }
}

/// No shell, privileged helper, path input from UI, glob, or recursive deletion.
/// The installation journal is separate from constraints-v1.json. Preview pixels are RAM-only.
enum AppRemoval {
    static func validateDomain(_ domain: String) throws {
        guard geteuid() != 0, InstallationLifecycle.domains.contains(domain) else {
            throw AppRemovalError.unsafeTarget(domain)
        }
    }

    private static func withConstraintFile(home: URL, domain: String, name: String = "constraints-v1.json",
                                           _ body: (Int32, String, stat) throws -> Void) throws {
        try validateDomain(domain)
        // Anchor each component to an open descriptor. Never follow a symlink,
        // including ancestors; a renamed parent cannot redirect unlinkat.
        var descriptor = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { throw AppRemovalError.operation("/", errno) }
        defer { close(descriptor) }
        let components = home.pathComponents.filter { $0 != "/" }
            + ["Library", "Application Support", "Tabora", domain]
        for component in components {
            guard component != ".", component != "..", !component.contains("/") else {
                throw AppRemovalError.unsafeTarget(component)
            }
            let next = openat(descriptor, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0 {
                if errno == ENOENT { return }
                throw AppRemovalError.operation(component, errno)
            }
            close(descriptor)
            descriptor = next
        }
        var parent = stat()
        guard fstat(descriptor, &parent) == 0, parent.st_uid == geteuid(),
              parent.st_mode & 0o022 == 0 else {
            throw AppRemovalError.unsafeTarget(domain)
        }
        var info = stat()
        guard fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return }
            throw AppRemovalError.operation(name, errno)
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1 else {
            throw AppRemovalError.unsafeTarget(name)
        }
        try body(descriptor, name, info)
    }

    static func removeConstraints(home: URL, domain: String, dryRun: Bool = false) throws {
        try withConstraintFile(home: home, domain: domain) { parent, name, _ in
            if !dryRun, unlinkat(parent, name, 0) != 0 { throw AppRemovalError.operation(name, errno) }
        }
    }

    static func cleanObsoleteAppSettings(home: URL, domain: String) throws {
        try withConstraintFile(home: home, domain: domain) { parent, name, original in
            let source = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard source >= 0 else { throw AppRemovalError.operation(name, errno) }
            let input = FileHandle(fileDescriptor: source, closeOnDealloc: true)
            var opened = stat()
            guard fstat(source, &opened) == 0, opened.st_dev == original.st_dev,
                  opened.st_ino == original.st_ino else { throw AppRemovalError.unsafeTarget(name) }
            let data = try input.readToEnd() ?? Data()
            guard let cleaned = try ConstraintStore.removingObsoleteFields(from: data) else { return }
            let temporary = ".cleanup-" + UUID().uuidString
            let destination = openat(parent, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard destination >= 0 else { throw AppRemovalError.operation(name, errno) }
            defer { _ = unlinkat(parent, temporary, 0) }
            let output = FileHandle(fileDescriptor: destination, closeOnDealloc: true)
            try output.write(contentsOf: cleaned)
            try output.synchronize()
            try output.close()
            var current = stat()
            guard fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  current.st_dev == original.st_dev, current.st_ino == original.st_ino,
                  current.st_nlink == 1 else { throw AppRemovalError.unsafeTarget(name) }
            guard renameat(parent, temporary, parent, name) == 0 else { throw AppRemovalError.operation(name, errno) }
        }
    }

    private static func pathHasNoSymlinkComponents(_ url: URL, directory: Bool) -> Bool {
        // URL.standardizedFileURL can rewrite /private/tmp to /tmp on macOS.
        // Validate actual components with descriptors instead of comparing URL aliases.
        guard url.isFileURL, url.path.hasPrefix("/") else { return false }
        let components = url.pathComponents.filter { $0 != "/" }
        guard !components.isEmpty else { return false }
        var descriptor = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        for (index, component) in components.enumerated() {
            guard component != ".", component != "..", !component.contains("/") else { return false }
            let isDirectory = directory || index < components.count - 1
            let flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | (isDirectory ? O_DIRECTORY : O_NONBLOCK)
            let next = openat(descriptor, component, flags)
            guard next >= 0 else { return false }
            close(descriptor)
            descriptor = next
        }
        var info = stat()
        return fstat(descriptor, &info) == 0
            && info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG)
    }

    static func validateApplication(_ url: URL, domain: String, home: URL) throws {
        try validateDomain(domain)
        let target = url
        let parent = target.deletingLastPathComponent()
        let allowedParents = [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
        guard target.pathExtension == "app", allowedParents.contains(parent),
              pathHasNoSymlinkComponents(target, directory: true),
              pathHasNoSymlinkComponents(target.appendingPathComponent("Contents/Info.plist"), directory: false),
              let bundle = Bundle(url: target), bundle.bundleIdentifier == domain,
              bundle.object(forInfoDictionaryKey: "CFBundleExecutable") as? String == "Tabora",
              pathHasNoSymlinkComponents(target.appendingPathComponent("Contents/MacOS/Tabora"), directory: false),
              FileManager.default.isWritableFile(atPath: parent.path) else {
            throw AppRemovalError.unsafeTarget(target.path)
        }
    }

    static func resetPreferences(domain: String, defaults: UserDefaults = .standard,
                                 preservingInstallationState: Bool) throws {
        try validateDomain(domain)
        let viewedRevision = defaults.persistentDomain(forName: domain)?[
            AppInformationNotice.viewedRevisionKey
        ] as? String
        defaults.removePersistentDomain(forName: domain)
        if preservingInstallationState {
            defaults.set(true, forKey: InstallationLifecycle.completionKey)
            AppSettings(defaults: defaults).initializeAssistPreference(newInstallation: true)
            // Preserve only the information revision actually viewed, not the current revision.
            if let viewedRevision {
                defaults.set(viewedRevision, forKey: AppInformationNotice.viewedRevisionKey)
            }
        }
        guard defaults.synchronize() else { throw AppRemovalError.operation(domain, EIO) }
    }

    static func removeDisplayRatios(domain: String, defaults: UserDefaults = .standard) throws {
        try validateDomain(domain)
        for key in (defaults.persistentDomain(forName: domain) ?? [:]).keys where key.hasPrefix(AppSettings.splitRatioPrefix) {
            defaults.removeObject(forKey: key)
        }
        guard defaults.synchronize() else { throw AppRemovalError.operation(domain, EIO) }
    }

    // Resolve login registration before deleting any preference or record.
    // The OS owns capture and control permissions; neither gates this operation.
    static func removeLoginItemIfNeeded(_ choice: AppRemovalChoice,
                                        service: LoginItemService = SMAppService.mainApp) throws {
        switch choice {
        case .settings, .everything:
            do { try LoginItem.setEnabled(false, service: service) }
            catch { throw AppRemovalError.loginItem(error) }
        case .obsolete, .constraints, .ratios:
            break
        }
    }

    static func perform(_ choice: AppRemovalChoice, domain: String, applicationURL: URL) throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        try validateDomain(domain)
        // A valid product domain alone does not authorize deleting the other
        // edition. Bind every removal choice to this running bundle.
        guard Bundle.main.bundleIdentifier == domain,
              Bundle.main.bundleURL == applicationURL else {
            throw AppRemovalError.unsafeTarget(domain)
        }
        if choice == .obsolete {
            try cleanObsoleteAppSettings(home: home, domain: domain)
            AppConstraintRegistry.shared.didCleanObsoleteFields()
            try ObsoleteSettings.removePreferences(keys: ObsoleteSettings.preferenceKeys, defaults: .standard, domain: domain)
            return
        }
        if choice == .ratios {
            try removeDisplayRatios(domain: domain)
            return
        }
        if choice == .everything {
            try validateApplication(applicationURL, domain: domain, home: home)
        }
        if choice != .settings {
            try removeConstraints(home: home, domain: domain, dryRun: true)
        }
        if choice == .everything {
            try withConstraintFile(home: home, domain: domain, name: "installation-v1.json") { _, _, _ in }
        }
        if choice == .everything || choice == .settings {
            do { try LoginOwnership.update(false, domain: domain, service: SMAppService.mainApp) }
            catch { throw AppRemovalError.loginItem(error) }
        }
        if choice != .settings { try removeConstraints(home: home, domain: domain) }
        if choice != .constraints {
            try resetPreferences(domain: domain, preservingInstallationState: choice == .settings)
        }
        if choice == .everything {
            try validateApplication(applicationURL, domain: domain, home: home)
            try withConstraintFile(home: home, domain: domain, name: "installation-v1.json") { parent, name, _ in
                if unlinkat(parent, name, 0) != 0 { throw AppRemovalError.operation(name, errno) }
            }
            // Recoverable removal of this exact bundle only. No Trash emptying.
            try FileManager.default.trashItem(at: applicationURL, resultingItemURL: nil)
        }
    }
}
