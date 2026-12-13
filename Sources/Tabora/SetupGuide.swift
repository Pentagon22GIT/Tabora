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
    private static let key = "initialSetupProgress.v1"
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

    @Published var stage = SetupStage.welcome
    @Published var language = L10n.language
    @Published var trusted = false
    @Published var capture = false
    @Published var wantsCapture = AppSettings.shared.windowPreviewsEnabled
    @Published var login = false
    @Published var gestures = AppSettings.shared.gestureSnapEnabled
    @Published var migration = AppSettings.shared.missionControlGroupMigrationEnabled
    @Published var selected = Set<String>()
    @Published var tiles: [Bool?] = Array(repeating: nil, count: 4)
    @Published var message = ""
    @Published var transitioning = false
    let singlePanel: SetupPanel?
    var firstRun: Bool { singlePanel == nil }
    @Published var loginError = false
    let migrationAvailable: Bool
    let installed: [SetupApplication]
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

    init(panel: SetupPanel? = nil, migrationAvailable: Bool, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        singlePanel = panel
        self.migrationAvailable = migrationAvailable && AppSettings.shared.linkedResizeEnabled
        installed = panel == nil ? SetupApplication.available(in: .shared) : []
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
        if window.contentView is NSHostingView<SetupGuideView> {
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
                    migration = progress.migration
                    selected = progress.selected.intersection(installed.map { $0.id })
                }
                wantsCapture = progress.wantsCapture
                trusted = AXIsProcessTrusted()
                stage = progress.destination(trusted: trusted, hasCandidates: !installed.isEmpty,
                                             recordingReturn: RecordingReturn.pending(in: defaults) == .guide)
            } else if RecordingReturn.pending(in: defaults) == .guide {
                // Earlier builds marked setup complete before the recording prompt.
                committed = true
                wantsCapture = true
                stage = .finish
            }
            if committed {
                capture = wantsCapture && CGPreflightScreenCaptureAccess()
                if capture { stage = .finish }
            }
        }
        let host = NSHostingView(rootView: SetupGuideView(guide: self))
        host.sizingOptions = []
        window.contentView = host
        window.setFrame(original, display: true)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        refreshDemoPlayback()
        if firstRun {
            if stage == .desktop || stage == .recording { go(stage, openingPanel: true) }
            markArrivalIfNeeded()
        }
        if let singlePanel {
            trusted = AXIsProcessTrusted()
            capture = singlePanel == .recording && CGPreflightScreenCaptureAccess()
            go(singlePanel.stage, openingPanel: true)
        }
    }

    private func markArrivalIfNeeded() {
        guard firstRun, committed, stage == .finish, !transitioning, window.isVisible else { return }
        SetupProgress.complete(in: defaults)
        completed = true
    }

    private func saveProgress(at destination: SetupStage? = nil) {
        guard firstRun, !completed else { return }
        SetupProgress(stage: destination ?? stage, language: language,
                      wantsCapture: wantsCapture, login: login, gestures: gestures,
                      migration: migration, selected: committed ? [] : selected).save(in: defaults)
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
        if firstRun && !completed {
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
        guard !firstRun || completed else { return }
        window.close()
    }

    var shouldRequestCapture: Bool { wantsCapture && !CGPreflightScreenCaptureAccess() }

    func completeChoices() {
        guard firstRun, !committed else { return }
        guard AXIsProcessTrusted() else { go(.permission); return }
        let settings = AppSettings.shared
        let initialLogin = SMAppService.mainApp.status
        let changeLogin = login != (initialLogin == .enabled || initialLogin == .requiresApproval)
        do {
            if changeLogin { try settings.setLaunchAtLogin(login) }
        } catch {
            login = settings.launchAtLogin
            loginError = true
            go(.options)
            return
        }
        do {
            try AppConstraintRegistry.shared.registerSizes(installed.filter { selected.contains($0.id) })
        } catch {
            message = error.localizedDescription
            return
        }
        if settings.gestureSnapEnabled != gestures { settings.gestureSnapEnabled = gestures }
        if migrationAvailable && settings.missionControlGroupMigrationEnabled != migration {
            settings.missionControlGroupMigrationEnabled = migration
        }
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
        if committed && next != .finish && next != .recording { return }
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
            trusted = AXIsProcessTrusted()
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
                self.openPanel(panel, requestPermission: !(openingPanel && self.firstRun && panel == .recording))
            }
        }
    }

    func openPanel(_ panel: SetupPanel, requestPermission: Bool = true) {
        guard stage.panel == panel else { return }
        timer?.invalidate()
        ready = false
        lastSettingsFrame = nil
        attempts = 0
        if panel == .control && !AXIsProcessTrusted() {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
        }
        if panel == .recording && requestPermission && !CGPreflightScreenCaptureAccess() {
            let destination: RecordingReturn = firstRun ? .guide : .general
            if !completed { destination.save(in: defaults) }
            _ = CGRequestScreenCaptureAccess()
            guard stage.panel == panel, window.delegate != nil else { return }
        }
        message = system.open(panel) ? "" : text("guide.open_failed")
        timer = Timer.scheduledTimer(withTimeInterval: 0.55, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    private func poll() {
        guard let panel = stage.panel else { return }
        let authorized = AXIsProcessTrusted()
        if trusted != authorized { trusted = authorized }
        if panel == .recording {
            let allowed = CGPreflightScreenCaptureAccess()
            if capture != allowed { capture = allowed }
            if firstRun && allowed {
                go(.finish)
                return
            }
        }
        if let settings = system.visibleFrame(), settings != lastSettingsFrame || authorized != positionedWithAccess {
            lastSettingsFrame = settings
            positionedWithAccess = authorized
            if let frame = system.adjacentGuide(for: settings, allowMove: authorized),
                window.frame != frame
            {
                window.setFrame(frame, display: true, animate: true)
            }
        }
        guard trusted else { return }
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
