import TaboraInstallKit
import ApplicationServices
import ServiceManagement
import SwiftUI

enum SetupStage: String, Codable {
    case welcome, permission, control, desktop, options, recording, sizes, finish

    var panel: SetupPanel? {
        switch self {
        case .control: return .control
        case .desktop: return .desktop
        case .recording: return .recording
        default: return nil
        }
    }

    var step: Int {
        switch self {
        case .welcome: return 1
        case .permission, .control: return 2
        case .desktop: return 3
        case .options: return 4
        case .recording, .sizes: return 5
        case .finish: return 6
        }
    }
}

// Pending choices are isolated from live preferences. After applying them,
// resume only recording instructions or the final page, never reapply settings.
struct SetupProgress: Codable {
    static let key = "initialSetupProgress.v1"
    let stage: SetupStage
    let language: AppLanguage
    let wantsCapture, login, gestures, migration: Bool
    let selected: Set<String>

    func save(in defaults: UserDefaults) {
        if let data = try? PropertyListEncoder().encode(self) {
            defaults.set(data, forKey: Self.key)
        }
    }

    static func load(in defaults: UserDefaults) -> Self? {
        guard let data = defaults.object(forKey: key) as? Data else { return nil }
        return try? PropertyListDecoder().decode(Self.self, from: data)
    }

    static func complete(in defaults: UserDefaults) {
        defaults.set(true, forKey: InstallationLifecycle.completionKey)
        defaults.removeObject(forKey: key)
        RecordingReturn.guide.clear(in: defaults)
    }

    func destination(trusted: Bool, hasCandidates: Bool, recordingReturn: Bool) -> SetupStage {
        if stage == .recording { return recordingReturn ? .finish : .recording }
        if stage == .finish { return .finish }
        if stage == .welcome { return .welcome }
        guard trusted else { return .permission }
        switch stage {
        case .permission, .control: return .desktop
        case .sizes where !hasCandidates: return .options
        default: return stage
        }
    }
}

@MainActor
final class SetupGuide: NSObject, ObservableObject, NSWindowDelegate {
    private let defaults: UserDefaults
    nonisolated static func supported(on version: OperatingSystemVersion) -> Bool { version.majorVersion >= 26 }

    // Recheck the live state at each boundary, even if polling just reported a grant.
    private let controlGranted: () -> Bool
    private let recordingGranted: () -> Bool
    private var resumeAfterControl: SetupStage?
    var isRecoveringControl: Bool { resumeAfterControl != nil }
    private var deferredRecording = false
    private var requestingPermission = false

    @Published var stage = SetupStage.welcome
    @Published var language = L10n.language
    @Published var trusted = false
    @Published var capture = false
    @Published var wantsCapture = AppSettings.shared.windowPreviewsEnabled
    @Published var login = false
    @Published var gestures = AppSettings.shared.gestureSnapEnabled
    @Published var selected = Set<String>()
    @Published var tiles: [Bool?] = Array(repeating: nil, count: 4)
    @Published var message = ""
    @Published var transitioning = false
    let osVersion: OperatingSystemVersion
    let singlePanel: SetupPanel?
    var firstRun: Bool { singlePanel == nil && upgrade == nil }
    @Published var loginError = false
    let upgrade: InstallationJournal?
    let installed: [SetupApplication]
    private(set) var openOperations = false

    func showOperations() {
        guard firstRun, stage == .finish, completed, !transitioning else { return }
        openOperations = true
        finish()
    }

    var onComplete: (() -> Void)?
    var onInterrupt: (() -> Void)?
    private var committed = false
    private var completed = false
    private let system = SetupSystemPanel()
    private let window = NSWindow(
        contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView],
        backing: .buffered, defer: false)
    @Published private(set) var playback = DemoClock()
    private var timer: Timer?
    private var serial = 0
    private var area = CGRect.zero
    private var original = CGRect.zero
    private var attempts = 0
    private var ready = false
    private var lastSettingsFrame: CGRect?
    private var positionedWithAccess = false
    private var guideWidth: CGFloat { min(344, max(290, area.width * 0.29)) }

    init(panel: SetupPanel? = nil, upgrade: InstallationJournal? = nil, defaults: UserDefaults = .standard,
         osVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
         controlGranted: @escaping () -> Bool = AXIsProcessTrusted,
         recordingGranted: @escaping () -> Bool = CGPreflightScreenCaptureAccess) {
        self.controlGranted = controlGranted
        self.recordingGranted = recordingGranted
        self.osVersion = osVersion
        self.defaults = defaults
        singlePanel = panel
        self.upgrade = upgrade
        installed = panel == nil && upgrade == nil ? SetupApplication.available(in: .shared) : []
        super.init()
        if let panel {
            stage = panel.stage
        } else {
            let status = SMAppService.mainApp.status
            login = status == .enabled || status == .requiresApproval
        }
        selected = Set(installed.filter { $0.selectedByDefault }.map { $0.id })
    }

    func text(_ key: String) -> String { L10n.text(key, language: language) }

    func show() {
        if window.contentView?.subviews.first is NSHostingView<SetupGuideView> {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        area = screen.visibleFrame.insetBy(dx: 10, dy: 10)
        original = centered()
        switch singlePanel {
        case .control: window.title = text("guide.control")
        case .recording: window.title = text("guide.capture")
        case .desktop: window.title = text("guide.desktop")
        case nil: window.title = text("setup.title")
        }
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = .controlBackgroundColor
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.delegate = self
        let center = NotificationCenter.default
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                     NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
            center.addObserver(self, selector: #selector(refreshDemoPlayback), name: name, object: NSApp)
        }
        if firstRun {
            completed = defaults.object(forKey: InstallationLifecycle.completionKey) as? Bool == true
            if !completed, let progress = SetupProgress.load(in: defaults) {
                language = progress.language
                committed = progress.stage == .recording || progress.stage == .finish
                if !committed {
                    login = progress.login
                    gestures = progress.gestures
                    selected = progress.selected.intersection(installed.map { $0.id })
                }
                wantsCapture = progress.wantsCapture
                trusted = controlGranted()
                stage = progress.destination(trusted: trusted, hasCandidates: !installed.isEmpty,
                                             recordingReturn: RecordingReturn.pending(in: defaults) == .guide)
            } else if RecordingReturn.pending(in: defaults) == .guide {
                // Earlier builds marked setup complete before the recording prompt.
                committed = true
                wantsCapture = true
                stage = .finish
            }
            if committed {
                trusted = controlGranted()
                if !completed && !trusted {
                    resumeAfterControl = stage
                    stage = .control
                }
                capture = trusted && wantsCapture && recordingGranted()
                if capture { stage = .finish }
            }
        }
        let host = NSHostingView(rootView: SetupGuideView(guide: self))
        host.sizingOptions = []
        // The outgoing snapshot must be a sibling, never a child of NSHostingView.
        let container = NSView(frame: CGRect(origin: .zero, size: original.size))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        window.contentView = container
        window.setFrame(original, display: true)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        refreshDemoPlayback()
        if let upgrade {
            window.title = text("upgrade.title")
            trusted = controlGranted()
            if upgrade.value.phase == .recording || upgrade.value.phase == .control {
                continueUpgrade(resuming: true)
            }
        }
        if firstRun {
            if stage.panel != nil { go(stage, openingPanel: true) }
            markArrivalIfNeeded()
        }
        if let singlePanel {
            trusted = controlGranted()
            capture = singlePanel == .recording && recordingGranted()
            go(singlePanel.stage, openingPanel: true)
        }
    }

    // A resumed permission panel may observe the OS, but must never issue
    // another request until the user explicitly chooses to do so.
    static func upgradeDestination(trusted: Bool, wantsCapture: Bool, capture: Bool, skipCapture: Bool) -> SetupStage {
        if !trusted { return .control }
        if wantsCapture && !capture && !skipCapture { return .recording }
        return .finish
    }

    func beginUpgrade() {
        guard let upgrade, upgrade.value.phase == .migration, stage == .welcome else { return }
        AppLanguage.persist(language, defaults: defaults)
        L10n.language = language
        continueUpgrade()
    }

    // "Check again" never prompts, reopens Settings or marks a missing permission granted.
    func checkControl() {
        guard stage == .control, !transitioning else { return }
        trusted = controlGranted()
        guard trusted else { message = text("guide.controlRetry"); return }
        message = ""
        if upgrade != nil { continueUpgrade() }
        else if firstRun {
            let destination = resumeAfterControl ?? .desktop
            resumeAfterControl = nil
            go(destination, openingPanel: destination == .recording)
        }
    }

    func continueUpgrade(resuming: Bool = false, skipCapture: Bool = false) {
        guard let upgrade, !completed, !transitioning else { return }
        if skipCapture && stage == .recording { deferredRecording = true }
        trusted = controlGranted()
        do {
            capture = trusted && wantsCapture && !deferredRecording && recordingGranted()
            let destination = Self.upgradeDestination(trusted: trusted, wantsCapture: wantsCapture,
                                                      capture: capture, skipCapture: deferredRecording)
            if destination != .finish {
                try upgrade.advance(destination == .control ? .control : .recording)
                go(destination, openingPanel: resuming || stage == .recording)
                return
            }
            try upgrade.advance(.ready)
            RecordingReturn.guide.clear(in: defaults)
            defaults.set(true, forKey: InstallationLifecycle.completionKey)
            completed = true
            go(.finish)
        } catch {
            timer?.invalidate()
            message = text("launch.protected")
        }
    }

    private func markArrivalIfNeeded() {
        guard firstRun, committed, stage == .finish, !transitioning, window.isVisible else { return }
        SetupProgress.complete(in: defaults)
        completed = true
    }

    private func saveProgress(at destination: SetupStage? = nil) {
        guard firstRun, !completed else { return }
        SetupProgress(stage: destination ?? resumeAfterControl ?? stage, language: language,
                      wantsCapture: wantsCapture, login: login, gestures: gestures,
                      migration: false, selected: committed ? [] : selected).save(in: defaults)
    }

    func prepareForTermination() {
        saveProgress()
        // AppKit closes windows after applicationWillTerminate. That close must
        // neither dismiss the pending guide nor start the app during shutdown.
        window.delegate = nil
        stop()
    }

    func windowDidBecomeKey(_ notification: Notification) { refreshDemoPlayback() }
    func windowDidResignKey(_ notification: Notification) { refreshDemoPlayback() }
    func windowDidChangeOcclusionState(_ notification: Notification) { refreshDemoPlayback() }
    func windowDidMiniaturize(_ notification: Notification) { refreshDemoPlayback() }
    func windowDidDeminiaturize(_ notification: Notification) { refreshDemoPlayback() }

    @objc private func refreshDemoPlayback() {
        // Only decorative demos pause. Panel tracking and permission checks are independent.
        let active = !transitioning && NSApp.isActive && !NSApp.isHidden && window.isKeyWindow &&
            window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
        let animate = active && stage.panel == nil && stage != .welcome
        if playback.running != animate { playback.setRunning(animate, at: Date()) }
    }

    private func stop() {
        serial += 1
        NotificationCenter.default.removeObserver(self)
        timer?.invalidate()
        if playback.running { playback.setRunning(false, at: Date()) }
        system.restorePosition()
    }

    func windowWillClose(_ notification: Notification) {
        stop()
        window.contentView = nil
        if upgrade != nil {
            if completed { onComplete?() } else { onInterrupt?() }
        } else if firstRun && !completed {
            // An explicit close is not the OS's quit-and-reopen action.
            RecordingReturn.guide.clear(in: defaults)
            saveProgress()
            onInterrupt?()
        } else {
            if firstRun {
                RecordingReturn.guide.clear(in: defaults)
            } else if singlePanel == .recording {
                RecordingReturn.general.clear(in: defaults)
            }
            onComplete?()
        }
    }

    func finish() {
        guard singlePanel != nil || completed else { return }
        window.close()
    }

    var shouldRequestCapture: Bool { wantsCapture && !recordingGranted() }

    func completeChoices() {
        guard firstRun, !committed else { return }
        guard controlGranted() else { go(.permission); return }
        let settings = AppSettings.shared
        let initialLogin = SMAppService.mainApp.status
        let changeLogin = login != (initialLogin == .enabled || initialLogin == .requiresApproval)
        do {
            if changeLogin { try settings.setLaunchAtLogin(login) }
        } catch {
            login = settings.launchAtLogin
            loginError = true
            go(.options)
            if error as? InstallError == .conflict { message = text("launch.loginConflict") }
            return
        }
        do {
            try AppConstraintRegistry.shared.registerSizes(installed.filter { selected.contains($0.id) })
        } catch {
            message = error.localizedDescription
            return
        }
        if settings.gestureSnapEnabled != gestures { settings.gestureSnapEnabled = gestures }
        if settings.windowPreviewsEnabled != wantsCapture { settings.windowPreviewsEnabled = wantsCapture }
        AppLanguage.persist(language, defaults: defaults)
        L10n.language = language
        AppInformationNotice.markViewed(defaults: defaults)
        committed = true
        let request = shouldRequestCapture
        let destination: SetupStage = request ? .recording : .finish
        saveProgress(at: destination)
        capture = wantsCapture && !request
        go(destination)
    }

    private func centered() -> CGRect {
        let w = min(636, area.width)
        let h = min(622, area.height)
        return CGRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h)
    }

    func go(_ next: SetupStage, openingPanel: Bool = false) {
        if let singlePanel, next != singlePanel.stage { return }
        if committed && next != .finish && next != .recording && !(next == .control && isRecoveringControl) { return }
        if firstRun && committed && !completed && next == .finish && !controlGranted() {
            trusted = false
            resumeAfterControl = .finish
            go(.control, openingPanel: true)
            return
        }
        timer?.invalidate()
        serial += 1
        let token = serial
        message = ""
        if stage.panel == nil, let screen = window.screen ?? NSScreen.main {
            area = screen.visibleFrame.insetBy(dx: 10, dy: 10)
            original = centered()
        }
        let entering = next.panel != nil
        let changingWidth = openingPanel || entering != (stage.panel != nil)
        if !entering {
            system.restorePosition()
            window.level = .normal
        }
        if next == .desktop { tiles = Array(repeating: nil, count: 4) }
        if next == .permission {
            trusted = controlGranted()
            if trusted && firstRun && stage == .welcome {
                go(.desktop)
                return
            }
        }
        let gap = SetupSystemPanel.gap
        let leftWidth = min(744, area.width - guideWidth - gap)
        let height = min(610, area.height)
        let left = CGRect(
            x: area.midX - (leftWidth + guideWidth + gap) / 2, y: area.midY - height / 2, width: leftWidth,
            height: height)
        let fallback = SetupSystemPanel.guideFrame(beside: left, area: area, width: guideWidth)
        let current = entering ? system.visibleFrame() : nil
        let right = current.flatMap { system.adjacentGuide(for: $0, allowMove: false) } ?? fallback
        let duration = changingWidth && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.42 : 0
        if !openingPanel, duration > 0, let view = window.contentView,
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        {
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let image = NSImage(size: view.bounds.size)
            image.addRepresentation(bitmap)
            let outgoing = NSImageView(frame: view.bounds)
            outgoing.image = image
            outgoing.imageScaling = .scaleNone
            outgoing.autoresizingMask = [.width, .height]
            view.addSubview(outgoing)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration * 0.8
                outgoing.animator().alphaValue = 0
            } completionHandler: {
                Task { @MainActor in outgoing.removeFromSuperview() }
            }
        }
        transitioning = duration > 0
        playback = DemoClock()
        stage = next
        if firstRun && (next == .control || next == .recording) { saveProgress() }
        window.makeKeyAndOrderFront(nil)
        refreshDemoPlayback()
        if duration == 0 { markArrivalIfNeeded() }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.8, 0.3, 1)
            if changingWidth { window.animator().setFrame(entering ? right : original, display: true) }
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.serial == token else { return }
                self.transitioning = false
                self.refreshDemoPlayback()
                if duration > 0 { self.markArrivalIfNeeded() }
                guard let panel = next.panel else { return }
                self.openPanel(panel, requestPermission: !openingPanel || self.singlePanel != nil)
            }
        }
    }

    func openPanel(_ panel: SetupPanel, requestPermission: Bool = true) {
        guard stage.panel == panel, window.delegate != nil, !requestingPermission else { return }
        requestingPermission = true
        defer { requestingPermission = false }
        let token = serial
        timer?.invalidate()
        ready = false
        lastSettingsFrame = nil
        attempts = 0
        if requestPermission && panel == .control && !controlGranted() {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
        }
        if panel == .recording, singlePanel == nil, !controlGranted() {
            returnToControl()
            return
        }
        if panel == .recording && requestPermission && !recordingGranted() {
            if !completed && upgrade == nil {
                let destination: RecordingReturn = firstRun ? .guide : .general
                destination.save(in: defaults)
            }
            _ = CGRequestScreenCaptureAccess()
        }
        guard token == serial, window.delegate != nil, stage.panel == panel else { return }
        message = system.open(panel) ? "" : text("guide.open_failed")
        timer = Timer.scheduledTimer(withTimeInterval: 0.55, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    private func returnToControl() {
        guard stage == .recording, singlePanel == nil else { return }
        if upgrade != nil {
            continueUpgrade(resuming: true)
        } else if committed && !completed {
            trusted = false
            resumeAfterControl = .recording
            go(.control, openingPanel: true)
        } else {
            go(.finish)
        }
    }

    private func poll() {
        guard let panel = stage.panel else { return }
        let authorized = controlGranted()
        if trusted != authorized { trusted = authorized }
        if panel == .recording {
            if !authorized && singlePanel == nil { returnToControl(); return }
            let allowed = recordingGranted()
            if capture != allowed { capture = allowed }
            if firstRun && allowed {
                go(.finish)
                return
            }
        }
        // On older systems position the migration guide once, without moving System Settings.
        let follow = Self.supported(on: osVersion)
        if (follow || lastSettingsFrame == nil), let settings = system.visibleFrame(),
           settings != lastSettingsFrame || authorized != positionedWithAccess {
            lastSettingsFrame = settings
            positionedWithAccess = authorized
            if let frame = system.adjacentGuide(for: settings, allowMove: follow && authorized),
                window.frame != frame
            {
                window.setFrame(frame, display: true, animate: true)
            }
        }
        guard trusted else { return }
        if !message.isEmpty && panel == .control { message = "" }
        if upgrade != nil && (panel == .control || capture) {
            // Changes observed in the background must not trigger another OS prompt.
            continueUpgrade(resuming: true)
            return
        }
        if panel == .desktop && !ready && attempts < 5 {
            attempts += 1
            system.discover()
            ready = system.states().allSatisfy { $0 != nil }
        }
        if panel == .desktop {
            let values = system.states()
            if values != tiles { tiles = values }
        }
    }
}
