import TaboraInstallKit
import AppKit
import ApplicationServices

@main
final class TaboraApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var session: SessionLock?
    private var installationLock: SessionLock?
    private var journal: InstallationJournal?
    private var launchHandled = false
    private var applicationHasStarted = false
    private var setupLanguage: AppLanguage? {
        guard Bundle.main.bundleIdentifier == Product.official else { return nil }
        return AppLanguage.hint(in: CommandLine.arguments)
    }
    private var needsInitialSetup = false
    private var needsAppInformationNotice = false
    private var guide: SetupGuide?
    private var setupWindow: InitialSetupWindowController?
    private var statusItem: NSStatusItem!
    private lazy var controller = SnapController()
    private lazy var splitLockNotice = SplitLockNotice()
    private let gestures = TrackpadSnapMonitor()
    private let shortcutManager = GlobalShortcutManager()
    private var shortcutRecording = false
    private var settingsWindowIsVisible = false
    private lazy var settingsWindow: SettingsWindowController = {
        let controller = SettingsWindowController()
        controller.onShowGuide = { [weak self] panel in
            MainActor.assumeIsolated { self?.showGuide(panel: panel) }
        }
        controller.onResetState = { [weak self] in self?.controller.reset() }
        controller.gestureRegistrationPending = { [weak self] in
            self?.controller.retryGestureRegistration != nil
        }
        controller.onVisibilityChange = { [weak self] isVisible in
            self?.settingsWindowIsVisible = isVisible
        }
        controller.onShortcutRecordingChange = { [weak self] recording in
            self?.shortcutRecording = recording
            self?.configureShortcuts()
        }
        controller.canEditAppManagement = { [weak self] in self?.controller.canEditAppManagement == true }
        controller.onAppExclusionsChanged = { [weak self] in
            self?.controller.appExclusionsDidChange()
            self?.configureShortcuts()
        }
        controller.onInputRestrictionsChanged = { [weak self] in self?.configureShortcuts() }
        controller.onConstraintMeasurementWillBegin = { [weak self] identity in
            self?.controller.beginConstraintMeasurement(windowIdentity: identity) ?? false
        }
        controller.onConstraintMeasurementDidEnd = { [weak self] in
            self?.controller.endConstraintMeasurement()
        }
        controller.onMissionControlPreviewMemoryLimitChange = { [weak self] value in
            self?.controller.setMissionControlPreviewMemoryLimitMiB(value)
        }
        controller.onMissionControlPreviewCacheClear = { [weak self] in
            self?.controller.clearMissionControlPreviewCache()
        }
        controller.onMissionControlGroupMigrationRuntimeStatusRequest = {
            [weak self] in
            self?.controller.groupSpaceMigrationRuntimeStatus
        }
        controller.onLanguageApply = { [weak self] language in
            self?.relaunch(using: language) ?? false
        }
        controller.onRemoval = { [weak self] choice in self?.removeApplicationData(choice) }
        return controller
    }()
    private var gestureObserver: NSObjectProtocol?
    private var settingsObserver: NSObjectProtocol?
    private var groupSpaceMigrationAPIAlertIsPresented = false

    static func main() {
        let app = NSApplication.shared
        let delegate = TaboraApp()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !launchHandled else { return }
        launchHandled = true
        let automatic = LaunchGate.isLoginLaunch(NSAppleEventManager.shared().currentAppleEvent)
        let domain = Bundle.main.bundleIdentifier ?? ""
        if domain == Product.preview {
            LaunchGate.ask("launch.preview")
            NSApp.terminate(nil)
            return
        }
        guard InstallationLifecycle.domains.contains(domain) else {
            // SwiftPM executables have no app bundle; do not let an unbundled copy
            // install global hooks beside a running edition.
            session = try? SessionLock("running.lock")
            guard session != nil else { NSApp.terminate(nil); return }
            startApplication()
            return
        }
        if domain == Product.official && !LocalFiles.installed(Bundle.main.bundleURL) {
            if !automatic { LaunchGate.ask("launch.location") }
            NSApp.terminate(nil)
            return
        }
        do {
            session = try LaunchGate.acquire(domain: domain, automatic: automatic)
            if session != nil && domain == Product.official {
                installationLock = try SessionLock("install.lock")
            }
        } catch {
            session = nil
            if !automatic { LaunchGate.ask("launch.busy") }
        }
        guard session != nil else { NSApp.terminate(nil); return }
        do {
            let product = try Product(info: Bundle.main.infoDictionary ?? [:])
            repeat {
                do {
                    journal = try InstallationJournal(current: product)
                    break
                } catch InstallError.older { throw InstallError.older }
                catch {
                    guard !automatic, LaunchGate.ask("launch.protected", action: "install.retry") else {
                        NSApp.terminate(nil)
                        return
                    }
                }
            } while true
        } catch {
            if !automatic { LaunchGate.ask(error as? InstallError == .older ? "install.older" : "launch.protected") }
            NSApp.terminate(nil)
            return
        }
        guard let journal else { NSApp.terminate(nil); return }
        do { try LoginOwnership.reconcile(domain: domain) }
        catch {
            if !automatic {
                LaunchGate.warn(error as? InstallError == .conflict ? "launch.loginConflict" : "launch.loginCheckFailed")
            }
        }
        needsInitialSetup = journal.value.phase == .initial
        needsAppInformationNotice = AppInformationNotice.needsPresentation(domain: domain)
        if !needsInitialSetup && journal.value.phase != .ready {
            showGuide(upgrade: journal)
            return
        }
        AppSettings.shared.initializeAssistPreference(newInstallation: needsInitialSetup)
        if needsInitialSetup { UserDefaults.standard.set(false, forKey: InstallationLifecycle.completionKey) }
        presentInitialOrStart()
    }

    @MainActor private func presentInitialOrStart() {
        if SetupGuide.supported(on: ProcessInfo.processInfo.operatingSystemVersion),
           needsInitialSetup || RecordingReturn.pending() == .guide {
            showGuide()
            return
        }
        if needsInitialSetup || needsAppInformationNotice {
            let setup = InitialSetupWindowController(
                language: (needsInitialSetup ? setupLanguage : nil) ?? L10n.language,
                presentation: needsInitialSetup ? .initialSetup : .informationUpdate
            )
            setupWindow = setup
            setup.onComplete = { [weak self, weak setup] in
                let showOperations = setup?.openOperations == true
                self?.setupWindow = nil
                self?.finishSetup(showOperations: showOperations)
            }
            setup.showWindow(nil)
            NSApplication.shared.activate(ignoringOtherApps: true)
            return
        }
        startApplication()
    }

    @MainActor private func showGuide(panel: SetupPanel? = nil, upgrade: InstallationJournal? = nil) {
        if let guide { guide.show(); return }
        if panel != nil {
            settingsWindow.window?.orderOut(nil)
            controller.setApplicationUIVisible(true)
        }
        let setup = SetupGuide(panel: panel, upgrade: upgrade)
        if panel == nil, let setupLanguage,
           needsInitialSetup || upgrade?.value.phase == .migration {
            setup.language = setupLanguage
        }
        guide = setup
        setup.onInterrupt = { NSApp.terminate(nil) }
        setup.onComplete = { [weak self, weak setup] in
            guard let self else { return }
            let showOperations = setup?.openOperations == true
            self.guide = nil
            if upgrade != nil {
                AppSettings.shared.initializeAssistPreference(newInstallation: false)
                self.presentInitialOrStart()
            } else if panel == nil { self.finishSetup(showOperations: showOperations) }
            else {
                self.controller.setApplicationUIVisible(false)
                self.settingsWindow.show()
            }
        }
        setup.show()
    }

    @MainActor private func finishSetup(showOperations: Bool) {
        do {
            if journal?.value.phase == .initial { try journal?.advance(.ready) }
            startApplication(showOperations: showOperations)
        } catch {
            LaunchGate.ask("launch.protected")
            NSApp.terminate(nil)
        }
    }

    private func startApplication(showOperations: Bool = false) {
        guard !applicationHasStarted else { return }
        applicationHasStarted = true
        gestures.target = { [weak self] in
            guard let c = self?.controller, c.canAcceptGestureSnap else { return nil }
            if self?.settingsWindowIsVisible == true {
                let point = NSEvent.mouseLocation
                let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
                if SettingsWindowController.ownsInput(NSApp.window(withWindowNumber: number)) { return nil }
            }
            guard let selection = c.windowService.windowServerSelectionSnapshot(),
                  !c.isSnapExcluded(pid: selection.pid, input: .gesture) else { return nil }
            return selection
        }
        gestures.bypassScroll = { [weak self] pid, point, began in
            guard let controller = self?.controller, controller.hasRestrictions(for: .gesture) else { return false }
            if controller.isSnapExcluded(pid: pid, input: .gesture) { return true }
            if let front = NSWorkspace.shared.frontmostApplication,
               controller.isSnapExcluded(pid: front.processIdentifier, input: .gesture) { return true }
            guard began || pid <= 0, let hit = controller.windowService.windowOcclusionSnapshot().first(where: {
                $0.layer >= 0 && $0.frame.contains(point)
            }) else { return false }
            return controller.isSnapExcluded(pid: hit.pid, input: .gesture)
        }
        controller.onActiveApplicationChange = { [weak self] in self?.configureShortcuts() }
        gestures.snap = { [weak self] zone, selection, press in
            guard AppSettings.shared.gestureSnapEnabled else { return }
            self?.controller.snapFocusedWindow(to: zone, input: .gesture, expecting: selection, optionPress: press)
        }
        gestureObserver = NotificationCenter.default.addObserver(
            forName: AppSettings.gestureDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            self?.configureGesture()
            self?.configureShortcuts()
        }
        controller.recoverShortcutRegistration = { [weak self] in self?.shortcutManager.retryMissingBindingsIfDue() }
        configureStatusItem()
        configureShortcuts()
        controller.onGroupSpaceMigrationAPIUnavailable = { [weak self] notice in
            self?.presentGroupSpaceMigrationAPIUnavailableAlert(notice)
        }
        settingsObserver = NotificationCenter.default.addObserver(
            forName: AppSettings.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in self?.configureShortcuts() }
        controller.pickerKeyboardEnabled = true
        controller.start()
        configureGesture()
        if showOperations {
            settingsWindow.show(destination: .page(.guide))
        } else if RecordingReturn.pending() == .general {
            settingsWindow.show(destination: .page(.general))
            RecordingReturn.general.clear()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        guide?.prepareForTermination()
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        gestures.stop()
        if let gestureObserver { NotificationCenter.default.removeObserver(gestureObserver) }
        if applicationHasStarted { controller.stop() }
    }

    nonisolated static let statusSymbol = "rectangle.split.2x1"

    private func configureStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: Self.statusSymbol, accessibilityDescription: "Tabora")

        statusItem.menu = makeStatusMenu()
    }

    func makeStatusMenu() -> NSMenu {
        let menu = NSMenu()
        @discardableResult
        func add(_ title: String, _ action: Selector?, key: String = "",
                 in parent: NSMenu, shortcut: ShortcutAction? = nil) -> NSMenuItem {
            let item = parent.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
            #if compiler(>=6.4)
            if #available(macOS 27.0, *) { item.preferredImageVisibility = .hidden }
            #endif
            // Resolve and clear any lazily supplied AppKit symbol (e.g. Settings).
            if item.image != nil { item.image = nil }
            item.representedObject = shortcut
            return item
        }
        func placement(_ zone: SnapZone, _ selector: Selector) {
            add(zone.displayName, selector, in: menu, shortcut: ShortcutAction(rawValue: zone.rawValue))
        }

        add(L10n.text("menu.pause"), #selector(toggleEnabled(_:)), in: menu)
        menu.addItem(.separator())
        placement(.leftHalf, #selector(snapLeft))
        placement(.rightHalf, #selector(snapRight))
        placement(.topHalf, #selector(snapTop))
        placement(.bottomHalf, #selector(snapBottom))
        menu.addItem(.separator())
        placement(.topLeft, #selector(snapTopLeft))
        placement(.topRight, #selector(snapTopRight))
        placement(.bottomLeft, #selector(snapBottomLeft))
        placement(.bottomRight, #selector(snapBottomRight))
        placement(.maximize, #selector(maximize))
        menu.addItem(.separator())
        add(ShortcutAction.restoreLast.title, #selector(restoreLast), in: menu, shortcut: .restoreLast)
        let groups = NSMenu()
        add(L10n.text("menu.detach_window"), #selector(detachFocusedWindowFromGroup), in: groups)
        add(L10n.text("menu.clear_locks"), #selector(clearLocks), in: groups)
        add(L10n.text("guide.groups"), nil, in: menu).submenu = groups
        menu.addItem(.separator())
        add(L10n.text("menu.check_updates"), #selector(checkForUpdates), in: menu)
        add(L10n.text("menu.settings"), #selector(openSettings), key: ",", in: menu)
        menu.addItem(.separator())
        add(L10n.text("menu.quit"), #selector(quit), key: "q", in: menu)
        menu.delegate = self
        return menu
    }

    static func updatePauseItem(_ item: NSMenuItem, enabled: Bool) {
        item.title = L10n.text(enabled ? "menu.pause" : "menu.resume")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if let item = menu.items.first { Self.updatePauseItem(item, enabled: controller.isEnabled) }
        Self.updateShortcutHints(in: menu, bindings: availableBindings(AppSettings.shared.shortcuts))
    }

    static func updateShortcutHints(in menu: NSMenu, bindings: [ShortcutAction: ShortcutBinding]) {
        for item in menu.items {
            guard let action = item.representedObject as? ShortcutAction else { continue }
            let binding = bindings[action]
            let equivalent = binding?.menuKeyEquivalent
            item.keyEquivalent = equivalent ?? ""
            item.keyEquivalentModifierMask = NSEvent.ModifierFlags(rawValue: UInt(binding?.modifiers ?? 0))
            item.allowsAutomaticKeyEquivalentLocalization = false
            item.allowsAutomaticKeyEquivalentMirroring = false
            item.title = action.title
            if equivalent == nil, let binding { item.title += "  " + binding.displayText }
        }
    }

    private func configureGesture() {
        controller.retryGestureRegistration = nil
        guard AppSettings.shared.gestureSnapEnabled else {
            gestures.stop()
            return
        }
        guard !gestures.start() else { return }
        var nextAttempt: TimeInterval = 0
        var retryDelay: TimeInterval = 1
        controller.retryGestureRegistration = { [weak self] in
            let now = ProcessInfo.processInfo.systemUptime
            guard let self, now >= nextAttempt, AXIsProcessTrusted() else { return }
            if self.gestures.start() {
                self.controller.retryGestureRegistration = nil
            } else {
                nextAttempt = now + retryDelay
                retryDelay = min(retryDelay * 2, 60)
            }
        }
    }

    private func availableBindings(_ bindings: [ShortcutAction: ShortcutBinding]) -> [ShortcutAction: ShortcutBinding] {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return bindings }
        return controller.availableBindings(bindings, for: pid)
    }

    private func configureShortcuts() {
        let frontExcluded = NSWorkspace.shared.frontmostApplication.map {
            controller.isSnapExcluded(pid: $0.processIdentifier)
        } ?? false
        guard !shortcutRecording, !frontExcluded else { shortcutManager.clear(); return }
        shortcutManager.register(bindings: availableBindings(AppSettings.shared.enabledShortcuts)) { [weak self] action in
            guard let self, self.controller.isControllerRunning, self.controller.isUserSessionActive,
                  !self.controller.isApplicationInteractionSuppressed,
                  !(NSApp.isActive && SettingsWindowController.ownsInput(NSApp.keyWindow)) else { return }
            if let front = NSWorkspace.shared.frontmostApplication,
               self.controller.isSnapExcluded(pid: front.processIdentifier) { return }
            if action == .toggleSplitLock {
                guard AppSettings.shared.gestureSnapEnabled else { return }
                AppSettings.shared.splitLockEnabled.toggle()
                self.splitLockNotice.show(enabled: AppSettings.shared.splitLockEnabled, on: NSScreen.main)
                if self.settingsWindowIsVisible { self.settingsWindow.refreshGestureOptions() }
            } else if action == .restoreLast {
                self.controller.restoreLast()
            } else if let zone = action.zone {
                if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
                   self.controller.isSnapExcluded(pid: pid, input: .shortcut) { return }
                self.controller.snapFocusedWindow(to: zone, input: .shortcut)
            }
        }
    }

    private func presentGroupSpaceMigrationAPIUnavailableAlert(
        _ notice: GroupSpaceMigrationAPIUnavailableNotice
    ) {
        guard !groupSpaceMigrationAPIAlertIsPresented else { return }
        groupSpaceMigrationAPIAlertIsPresented = true
        controller.setApplicationUIVisible(true)
        defer {
            groupSpaceMigrationAPIAlertIsPresented = false
            controller.setApplicationUIVisible(false)
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.text("migration.api_unavailable.title")
        let currentSystem = ProcessInfo.processInfo.operatingSystemVersionString
        alert.informativeText = L10n.format(
            "migration.api_unavailable.detail",
            currentSystem,
            notice.kind.localizedDescription
        )
        alert.addButton(withTitle: L10n.text("migration.api_unavailable.disable"))
        let closeButton = alert.addButton(withTitle: L10n.text("common.close_without_changes"))
        closeButton.keyEquivalent = "\u{1b}"
        NSApplication.shared.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            AppSettings.shared.missionControlGroupMigrationEnabled = false
        }
    }

    @objc private func toggleEnabled(_ sender: NSMenuItem) {
        controller.isEnabled.toggle()
        Self.updatePauseItem(sender, enabled: controller.isEnabled)
    }

    @objc private func snapLeft() { controller.snapFocusedWindow(to: .leftHalf, input: .menu) }
    @objc private func snapRight() { controller.snapFocusedWindow(to: .rightHalf, input: .menu) }
    @objc private func snapTop() { controller.snapFocusedWindow(to: .topHalf, input: .menu) }
    @objc private func snapBottom() { controller.snapFocusedWindow(to: .bottomHalf, input: .menu) }
    @objc private func snapTopLeft() { controller.snapFocusedWindow(to: .topLeft, input: .menu) }
    @objc private func snapTopRight() { controller.snapFocusedWindow(to: .topRight, input: .menu) }
    @objc private func snapBottomLeft() { controller.snapFocusedWindow(to: .bottomLeft, input: .menu) }
    @objc private func snapBottomRight() { controller.snapFocusedWindow(to: .bottomRight, input: .menu) }
    @objc private func maximize() { controller.snapFocusedWindow(to: .maximize, input: .menu) }
    @objc private func restoreLast() { controller.restoreLast() }
    @objc private func clearLocks() { controller.clearLocks() }
    @objc private func detachFocusedWindowFromGroup() {
        controller.detachFocusedWindowFromExplicitGroup()
    }
    @MainActor @objc private func openSettings() { if let guide { guide.show() } else { settingsWindow.show() } }

    @objc private func checkForUpdates() {
        guard let url = URL(string: "https://github.com/Pentagon22GIT/Tabora/releases/latest") else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func quit() {
        NSApplication.shared.terminate(nil)
    }

    private func removeApplicationData(_ choice: AppRemovalChoice) {
        if choice == .obsolete {
            do {
                try AppRemoval.perform(choice, domain: Bundle.main.bundleIdentifier ?? "",
                                       applicationURL: Bundle.main.bundleURL)
            } catch { NSAlert(error: error).runModal() }
            return
        }
        // Stop capture, observers and writers before deleting persistent state.
        guard controller.prepareForRemoval() else {
            let alert = NSAlert()
            alert.messageText = L10n.text("settings.language.busy.title")
            alert.informativeText = L10n.text("cleanup.busy")
            alert.runModal()
            return
        }
        gestures.stop()
        if let gestureObserver { NotificationCenter.default.removeObserver(gestureObserver) }
        shortcutManager.clear()
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        settingsObserver = nil
        do {
            try AppRemoval.perform(choice, domain: Bundle.main.bundleIdentifier ?? "",
                                   applicationURL: Bundle.main.bundleURL)
        } catch {
            let alert = NSAlert()
            alert.messageText = L10n.text("cleanup.error")
            if case AppRemovalError.loginItem = error {
                alert.informativeText = error.localizedDescription
            } else {
                alert.informativeText = error.localizedDescription + "\n\n" + L10n.text("cleanup.failure_note")
            }
            alert.runModal()
        }
        NSApplication.shared.terminate(nil)
    }

    private func relaunch(using language: AppLanguage) -> Bool {
        let appURL = Bundle.main.bundleURL
        guard appURL.pathExtension == "app" else { return false }

        let script = """
        readonly tabora_relaunch_parent_pid="$1"
        readonly tabora_relaunch_app_path="$2"
        tabora_relaunch_attempt=0
        while /bin/kill -0 "$tabora_relaunch_parent_pid" 2>/dev/null && [ "$tabora_relaunch_attempt" -lt 150 ]; do
          /bin/sleep 0.1
          tabora_relaunch_attempt=$((tabora_relaunch_attempt + 1))
        done
        /bin/kill -0 "$tabora_relaunch_parent_pid" 2>/dev/null && exit 1
        exec /usr/bin/open -g "$tabora_relaunch_app_path"
        """
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [
            "-c",
            script,
            "tabora-relauncher",
            String(ProcessInfo.processInfo.processIdentifier),
            appURL.path
        ]
        do {
            try helper.run()
        } catch {
            return false
        }

        AppLanguage.persist(language)
        UserDefaults.standard.synchronize()
        NSApplication.shared.terminate(nil)
        return true
    }
}
