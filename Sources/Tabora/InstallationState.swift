import AppKit
import ServiceManagement
import TaboraInstallKit

struct InstallationState: Codable, Equatable {
    enum Phase: String, Codable { case initial, migration, control, recording, ready }
    let schema: Int
    let completed: Product?
    let target: Product
    var phase: Phase

    static func resolve(
        current: Product, previous: Self?, preferences: [String: Any],
        records: Bool
    ) throws -> Self {
        try current.validate()
        if let previous {
            guard previous.schema == 1, previous.target.domain == current.domain,
                previous.phase != .ready || previous.completed == previous.target
            else { throw InstallError.invalid }
            let change = try current.change(from: previous.target)
            if let completed = previous.completed { _ = try previous.target.change(from: completed) }
            var phase = previous.phase
            if change == .signature || change == .project {
                phase = phase == .initial ? .initial : .migration
            }
            return Self(
                schema: 1, completed: phase == .ready ? current : previous.completed,
                target: current, phase: phase)
        }
        let key = InstallationLifecycle.completionKey
        if preferences[key] != nil && !(preferences[key] is Bool) { throw InstallError.invalid }
        let existing = !InstallationLifecycle.needsSetup(stored: preferences, records: records)
        let phase: Phase = !existing ? .initial : current.domain == Product.official ? .migration : .ready
        return Self(schema: 1, completed: phase == .ready ? current : nil, target: current, phase: phase)
    }

    func finished() -> Self { Self(schema: 1, completed: target, target: target, phase: .ready) }
}

final class InstallationJournal {
    let url: URL
    private(set) var value: InstallationState

    init(
        current: Product, root: URL = LocalFiles.support, defaults: UserDefaults = .standard,
        preferenceRoot: URL = LocalFiles.home.appendingPathComponent("Library/Preferences")
    ) throws {
        try current.validate()
        let folder = root.appendingPathComponent(current.domain)
        url = folder.appendingPathComponent("installation-v1.json")
        _ = try LocalFiles.exists(folder, directory: true)
        let old = try LocalFiles.read(url).map { try JSONDecoder().decode(InstallationState.self, from: $0) }
        let preferences = defaults.persistentDomain(forName: current.domain) ?? [:]
        if preferences.isEmpty,
            let data = try LocalFiles.read(preferenceRoot.appendingPathComponent(current.domain + ".plist"))
        {
            guard let dict = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                dict.isEmpty
            else { throw InstallError.unreadable }
        }
        if old?.phase != .ready, preferences[SetupProgress.key] != nil, SetupProgress.load(in: defaults) == nil {
            throw InstallError.invalid
        }
        var hasRecords = false
        if old == nil, let data = try LocalFiles.read(folder.appendingPathComponent("constraints-v1.json")) {
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                object["schemaVersion"] as? Int == ConstraintStore.schemaVersion,
                object["records"] is [Any]
            else { throw InstallError.invalid }
            hasRecords = true
        }
        value = try InstallationState.resolve(
            current: current, previous: old, preferences: preferences, records: hasRecords)
        // A completed first run may have been interrupted between saving defaults and finalizing the journal.
        if value.phase == .initial, preferences[InstallationLifecycle.completionKey] as? Bool == true {
            value = value.finished()
        }
        if old != value {
            try LocalFiles.ensureFolder(folder)
            try save(value)
        }
    }

    private func save(_ next: InstallationState) throws {
        try JSONEncoder().encode(next).write(to: url, options: .atomic)
        value = next
    }

    func advance(_ phase: InstallationState.Phase) throws {
        if phase == .ready {
            try save(value.finished())
            return
        }
        var next = value
        next.phase = phase
        if next != value { try save(next) }
    }
}

// SMAppService.mainApp controls only its own registration. Record successful
// registrations across editions without modifying another app's login item.
enum LoginOwnership {
    static var file: URL { LocalFiles.support.appendingPathComponent("login-owner") }
    static func owner(at url: URL) throws -> String? {
        guard let data = try LocalFiles.read(url), !data.isEmpty else { return nil }
        guard let owner = String(data: data, encoding: .utf8), InstallationLifecycle.domains.contains(owner)
        else { throw InstallError.invalid }
        return owner
    }
    static func active(_ status: SMAppService.Status) -> Bool { status == .enabled || status == .requiresApproval }
    static func update(
        _ enabled: Bool, domain: String, service: LoginItemService,
        url: URL = file
    ) throws {
        try LocalFiles.ensureFolder(url.deletingLastPathComponent())
        let held = try owner(at: url)
        if enabled, let held, held != domain { throw InstallError.conflict }
        if enabled { try Data(domain.utf8).write(to: url, options: .atomic) }
        do { try LoginItem.setEnabled(enabled, service: service) } catch {
            if enabled && held == nil && !active(service.status) { try Data().write(to: url, options: .atomic) }
            throw error
        }
        if !enabled && held == domain { try Data().write(to: url, options: .atomic) }
    }

    static func reconcile(domain: String, service: LoginItemService = SMAppService.mainApp, url: URL = file) throws {
        let held = try owner(at: url)
        let status = service.status
        if active(status) {
            if let held {
                guard held == domain else { throw InstallError.conflict }
                return
            }
            try Data(domain.utf8).write(to: url, options: .atomic)
        } else if status == .notRegistered || status == .notFound, held == domain {
            try Data().write(to: url, options: .atomic)
        }
    }
}
