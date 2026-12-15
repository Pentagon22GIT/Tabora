import AppKit
import Security
import SwiftUI
import TaboraInstallKit

private struct Target: Equatable {
    let url: URL
    let previous: Product?
    let product: Product
    var isUpdate: Bool { previous != nil && previous != product }
    var needsVersionLabel: Bool { isUpdate && previous?.version == product.version }
    var doneKey: String {
        if previous == product { return "install.opened" }
        return isUpdate ? "upgrade.done" : "install.done"
    }
    var action: String {
        previous == nil ? "install.new" : previous == product ? "install.open" : "install.update"
    }
}

private struct Package {
    let source: URL
    let product: Product
    let roots: [URL]
    let preview: Bool
    let team: String
    let legacy: String

    init(testRoot: URL? = nil) throws {
        let bundle = Bundle.main
        preview = bundle.bundleIdentifier == Product.preview + ".installer"
        guard bundle.bundleIdentifier == Product.official + ".installer" || preview,
            let source = bundle.sharedSupportURL?.appendingPathComponent("Tabora.app")
        else {
            throw InstallError.invalid
        }
        self.source = source
        team = bundle.object(forInfoDictionaryKey: "TaboraTeam") as? String ?? ""
        legacy = bundle.object(forInfoDictionaryKey: "TaboraLegacyLeaf") as? String ?? ""
        product = try Product(info: Self.info(source))
        roots =
            preview
            ? [
                testRoot
                    ?? LocalFiles.home.appendingPathComponent("Library/Application Support/Tabora Preview/Applications")
            ] : LocalFiles.applications
        guard product.domain == (preview ? Product.preview : Product.official),
            product.version == bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            String(product.build) == bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        else { throw InstallError.invalid }
        try verify(source)
    }

    static func info(_ url: URL) throws -> [String: Any] {
        // A fresh read, never NSBundle's cached Info.plist after an exchange.
        let data = try Data(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            info["CFBundleExecutable"] as? String == "Tabora"
        else { throw InstallError.invalid }
        return info
    }

    func check(_ url: URL, allowLegacy: Bool) throws -> Product {
        guard try LocalFiles.exists(url, directory: true) else { throw InstallError.unreadable }
        let found = try Product(info: Self.info(url), allowLegacy: allowLegacy)
        guard found.domain == product.domain else { throw InstallError.conflict }
        var requirement = "identifier \"\(product.domain)\""
        if !preview {
            if found.generation == 0 {
                guard legacy.range(of: "^[A-F0-9]{40}$", options: .regularExpression) != nil else {
                    throw InstallError.invalid
                }
                requirement += " and certificate leaf = H\"\(legacy)\""
            } else {
                guard team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil else {
                    throw InstallError.invalid
                }
                requirement +=
                    " and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
            }
        }
        var code: SecStaticCode?
        var rule: SecRequirement?
        let flags = SecCSFlags(rawValue: 0)
        guard SecStaticCodeCreateWithPath(url as CFURL, flags, &code) == errSecSuccess, let code,
            SecRequirementCreateWithString(requirement as CFString, flags, &rule) == errSecSuccess, let rule,
            SecStaticCodeCheckValidity(
                code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate), rule) == errSecSuccess
        else { throw InstallError.invalid }
        return found
    }

    func verify(_ url: URL) throws {
        guard try check(url, allowLegacy: false) == product else { throw InstallError.invalid }
    }

    func targets() throws -> [Target] {
        let paths = roots.map { $0.appendingPathComponent("Tabora.app") }
        var candidates = paths
        if !preview {
            for found in NSWorkspace.shared.urlsForApplications(withBundleIdentifier: product.domain)
            where LocalFiles.installed(found) && !candidates.contains(where: { $0.path == found.path }) {
                candidates.append(found)
            }
        }
        var targets = [Target]()
        for root in roots { _ = try LocalFiles.exists(root, directory: true) }
        for url in candidates {
            guard try LocalFiles.exists(url, directory: true) else { continue }
            guard url.standardizedFileURL.path == url.resolvingSymlinksInPath().path else { throw InstallError.invalid }
            let existing = try check(url, allowLegacy: !preview)
            _ = try product.change(from: existing)
            targets.append(Target(url: url, previous: existing, product: product))
        }
        if targets.isEmpty {
            let index = preview || FileManager.default.isWritableFile(atPath: roots[0].path) ? 0 : 1
            targets.append(Target(url: paths[index], previous: nil, product: product))
        }
        return targets
    }

    @MainActor func stopPrevious(_ target: Target) async throws {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: product.domain)
            .filter { !$0.isTerminated }
        guard !running.isEmpty else { return }
        guard running.count == 1, let instance = running.first,
            target.previous != nil, instance.bundleURL?.path == target.url.path,
            instance.terminate()
        else { throw InstallError.busy }
        for _ in 0..<80 {
            if instance.isTerminated { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw InstallError.busy
    }

    @discardableResult func install(_ target: Target) throws -> URL {
        let folder = target.url.deletingLastPathComponent()
        try LocalFiles.ensureFolder(folder)
        guard FileManager.default.isWritableFile(atPath: folder.path) else { throw InstallError.permission }
        let lock = try SessionLock("install.lock", root: preview ? roots[0] : LocalFiles.support)
        defer { withExtendedLifetime(lock) {} }
        let transaction = Replacement(source: source, destination: target.url)
        let backup = try transaction.commit(
            replacing: target.previous != nil,
            checkTarget: {
                guard try targets().contains(target),
                    !NSRunningApplication.runningApplications(withBundleIdentifier: product.domain).contains(where: {
                        !$0.isTerminated
                    })
                else { throw InstallError.busy }
            }, verify: verify)
        return backup
    }

    func restore(_ target: Target, backup: URL) throws {
        let lock = try SessionLock("install.lock", root: preview ? roots[0] : LocalFiles.support)
        defer { withExtendedLifetime(lock) {} }
        guard let old = target.previous,
            !NSRunningApplication.runningApplications(withBundleIdentifier: product.domain).contains(where: {
                !$0.isTerminated
            })
        else { throw InstallError.restore }
        let prior = backup.appendingPathComponent(target.url.lastPathComponent)
        guard try check(prior, allowLegacy: true) == old else { throw InstallError.restore }
        try verify(target.url)
        guard renamex_np(prior.path, target.url.path, UInt32(RENAME_SWAP)) == 0 else { throw InstallError.restore }
    }
}

@MainActor private final class Model: ObservableObject {
    // Neither opening nor cancelling the installer should create app preferences.
    private let preferred: DistributionLanguage = {
        let stored = Bundle.main.bundleIdentifier == Product.official + ".installer"
            ? UserDefaults.standard.persistentDomain(forName: Product.official)?[DistributionLanguage.defaultsKey] as? String
            : nil
        return .preferred(stored: stored, system: Locale.preferredLanguages)
    }()
    @Published var selection: DistributionLanguage?
    var language: DistributionLanguage { selection ?? preferred }
    @Published var options = [Target]()
    @Published var selected = 0
    @Published var message = "install.check"
    @Published var busy = true
    @Published var completed = false
    var package: Package?
    var descriptionKey: String {
        guard message == "install.info", let target else { return message }
        return target.previous == nil
            ? "install.fresh" : target.product == target.previous ? "install.current" : message
    }
    var target: Target? { options.indices.contains(selected) ? options[selected] : nil }

    func reload() async {
        busy = true
        message = "install.check"
        do {
            let result = try await Task.detached {
                let candidate = try Package()
                return (candidate, try candidate.targets())
            }.value
            package = result.0
            selected = result.1.count > 1 ? -1 : 0
            options = result.1
            message = result.0.preview ? "install.preview" : "install.info"
            busy = false
        } catch { fail(error) }
    }

    func fail(_ error: Error) {
        switch error as? InstallError {
        case .older: message = "install.older"
        case .busy: message = "launch.busy"
        case .permission: message = "install.permission"
        case .restore: message = "install.restore"
        default: message = "install.error"
        }
        options = []
        busy = false
    }

    func perform() async {
        guard !busy else { return }
        guard let package, let target else {
            await reload()
            return
        }
        busy = true
        do {
            message = "install.check"
            guard try await Task.detached(operation: { try package.targets().contains(target) }).value else {
                throw InstallError.invalid
            }
            var backup: URL?
            if target.product != target.previous {
                if target.previous != nil
                    && !FileManager.default.isWritableFile(atPath: target.url.deletingLastPathComponent().path)
                {
                    throw InstallError.permission
                }
                message = target.isUpdate ? "install.updating" : "install.copy"
                try await package.stopPrevious(target)
                backup = try await Task.detached { try package.install(target) }.value
            }
            if !package.preview {
                do {
                    let configuration = NSWorkspace.OpenConfiguration()
                    if let selection, target.previous != target.product {
                        configuration.arguments = [selection.setupArgument]
                    }
                    let launched = try await NSWorkspace.shared.openApplication(at: target.url, configuration: configuration)
                    guard launched.bundleURL?.path == target.url.path else { throw InstallError.conflict }
                } catch {
                    if let backup, target.previous != nil {
                        do { try package.restore(target, backup: backup) } catch { throw InstallError.restore }
                    }
                    throw error
                }
                // Leave the backup in place if macOS cannot move it to Trash.
                if let backup { try? FileManager.default.trashItem(at: backup, resultingItemURL: nil) }
            }
            message = target.doneKey
            completed = true
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            NSApp.terminate(nil)
        } catch { fail(error) }
    }
}

private struct InstallerView: View {
    @ObservedObject var model: Model
    private func t(_ key: String) -> String {
        (model.language.resource(in: .main) ?? Bundle.main).localizedString(forKey: key, value: key, table: nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Image(systemName: "globe").foregroundStyle(.secondary)
                Picker(t("settings.language.title"), selection: Binding(
                    get: { model.language }, set: { model.selection = $0 }
                )) {
                    ForEach(DistributionLanguage.allCases, id: \.self) { language in
                        let key = "language.name." + language.rawValue
                        Text((language.resource(in: .main) ?? Bundle.main)
                            .localizedString(forKey: key, value: language.rawValue, table: nil)).tag(language)
                    }
                }.labelsHidden().fixedSize()
            }.padding(.horizontal, 22).padding(.top, 30)
            VStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 84, height: 84)
                Text("Tabora").font(.system(size: 22, weight: .semibold))
                if model.options.count > 1 && model.target == nil {
                    Picker(t("install.target"), selection: $model.selected) {
                        Text(t("install.target")).tag(-1)
                        ForEach(model.options.indices, id: \.self) { i in Text(model.options[i].url.path).tag(i) }
                    }
                }
                if let target = model.target {
                    VStack(spacing: 12) {
                        HStack(spacing: 12) {
                            if let old = target.previous, old != target.product {
                                Text(target.needsVersionLabel
                                    ? t("install.previous") + " v" + old.version : "v" + old.version)
                                    .foregroundStyle(.secondary)
                                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                            }
                            Text(target.needsVersionLabel
                                ? t("install.newVersion") + " v" + target.product.version : "v" + target.product.version)
                                .fontWeight(.semibold)
                        }.font(.title3).monospacedDigit()
                        Divider()
                        if model.options.count > 1 {
                            Picker(t("install.target"), selection: $model.selected) {
                                ForEach(model.options.indices, id: \.self) { i in Text(model.options[i].url.path).tag(i)
                                }
                            }
                        } else {
                            Label(target.url.path, systemImage: "folder").lineLimit(2).truncationMode(.middle)
                        }
                    }.padding(16).background(
                        Color(
                            nsColor: .init(name: nil) { a in
                                let level = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 0.17 : 0.976
                                return NSColor(srgbRed: level, green: level + 0.005, blue: level + 0.014, alpha: 1)
                            }), in: RoundedRectangle(cornerRadius: 12))
                }
                Text(t(model.descriptionKey)).foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                if model.busy && !model.completed { ProgressView().controlSize(.small) }
            }.padding(.horizontal, 34).frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Button(t("cleanup.cancel")) { NSApp.terminate(nil) }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(t(model.target?.action ?? (model.options.isEmpty ? "install.retry" : "install.target"))) {
                    Task { await model.perform() }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(!model.options.isEmpty && model.target == nil)
            }.controlSize(.large).padding(.horizontal, 22).padding(.vertical, 15)
        }.disabled(model.busy).background(Color(nsColor: .controlBackgroundColor))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@main @MainActor final class Installer: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let model = Model()
    private var window: NSWindow!
    static func main() {
        let app = NSApplication.shared
        if Bundle.main.bundleIdentifier == Product.preview + ".installer",
            CommandLine.arguments.contains("--check-preview")
        {
            do { try inspectPreview() } catch {
                print("preview check failed: \(error)")
                exit(1)
            }
            return
        }
        let delegate = Installer()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
    // Exercised only by the isolated, ad-hoc preview distribution.
    private static func inspectPreview() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TaboraPreview-" + UUID().uuidString)
        let package = try Package(testRoot: root)
        guard package.preview, let target = try package.targets().first, target.previous == nil
        else { throw InstallError.invalid }
        try package.install(target)
        guard let installed = try package.targets().first, installed.previous == package.product else {
            throw InstallError.invalid
        }
        let model = Model()
        model.package = package
        model.options = [
            Target(url: URL(fileURLWithPath: "/Applications/Tabora.app"), previous: nil, product: package.product)
        ]
        model.message = "install.info"
        model.busy = false
        let view = NSHostingView(rootView: InstallerView(model: model))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 554, height: 466),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        view.sizingOptions = []
        window.contentView = view
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        func legacy(_ version: String) throws -> Product {
            try Product(info: [
                "CFBundleIdentifier": Product.preview, "TaboraEdition": "preview",
                "CFBundleShortVersionString": version, "CFBundleVersion": "5",
            ], allowLegacy: true)
        }
        let cases: [(String, Product?, String, String)] = [
            ("install", nil, "install.new", "install.done"),
            ("update", try legacy("0.0.5"), "install.update", "upgrade.done"),
            ("v1", try legacy(package.product.version), "install.update", "upgrade.done"),
            ("same", package.product, "install.open", "install.opened"),
        ]
        for language in DistributionLanguage.allCases {
            model.selection = language
            guard let resource = model.language.resource(in: .main) else { throw InstallError.invalid }
            for (name, old, action, done) in cases {
                let option = Target(url: URL(fileURLWithPath: "/Applications/Tabora.app"),
                                    previous: old, product: package.product)
                model.options = [option]
                guard option.action == action, option.doneKey == done, option.needsVersionLabel == (name == "v1")
                else { throw InstallError.invalid }
                for key in [action, done, model.descriptionKey, "install.previous", "install.newVersion",
                            "install.updating", "language.name." + language.rawValue] {
                    guard resource.localizedString(forKey: key, value: key, table: nil) != key
                    else { throw InstallError.invalid }
                }
                for mode in [NSAppearance.Name.aqua, .darkAqua] {
                    window.appearance = NSAppearance(named: mode)
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
                    view.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
                    else { throw InstallError.invalid }
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw InstallError.invalid }
                    let file = language.rawValue + "-" + name + "-" + mode.rawValue + ".png"
                    try png.write(to: root.appendingPathComponent(file))
                }
            }
        }
        print(root.path)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 554, height: 466),
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: InstallerView(model: model))
        host.sizingOptions = []
        window.contentView = host
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        Task { await model.reload() }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        model.busy && model.target != nil && !model.completed ? .terminateCancel : .terminateNow
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !model.busy || model.target == nil || model.completed else { return false }
        NSApp.terminate(nil)
        return false
    }
}
