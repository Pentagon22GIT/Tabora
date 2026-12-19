import TaboraInstallKit
import ApplicationServices
import AppKit
import UniformTypeIdentifiers
import CoreGraphics
import CoreText
import ServiceManagement
import SwiftUI

enum SettingsTitleFont {
    static let title = "Tabora"
    static let font: NSFont = {
        let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
        return load(from: bundle.url(forResource: "TaboraFont-Regular", withExtension: "otf"))
    }()

    static func load(from url: URL?) -> NSFont {
        let fallback = NSFont.systemFont(ofSize: 20, weight: .semibold)
        guard let url, let provider = CGDataProvider(url: url as CFURL),
              let face = CGFont(provider), face.postScriptName as String? == "TaboraFont-Regular" else {
            return fallback
        }
        let font = CTFontCreateWithGraphicsFont(face, 20, nil, nil)
        let characters = Array(title.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        guard CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count) else { return fallback }
        return font as NSFont
    }
}

enum SettingsCategory: Int, CaseIterable {
    case general, resize, movement, ratios, tabRecords, gesture, detection, commands, guide, experimental

    var symbol: String {
        switch self {
        case .guide: return "book"
        case .general: return "gearshape"
        case .ratios: return "rectangle.split.2x1"
        case .commands: return "command"
        case .tabRecords: return "ruler"
        case .experimental: return "flask"
        case .movement: return "macwindow"
        case .resize: return "arrow.left.and.right"
        case .gesture: return "hand.draw"
        case .detection: return "cursorarrow.motionlines"
        }
    }

    var title: String {
        switch self {
        case .guide: return L10n.text("operations.title")
        case .movement: return L10n.text("settings.general.window_movement")
        case .resize: return L10n.text("settings.section.resize")
        case .gesture: return L10n.text("settings.nav.gesture")
        case .detection: return L10n.text("settings.general.drag_detection.title")
        case .general: return L10n.text("settings.category.general")
        case .ratios: return L10n.text("settings.ratio.title")
        case .commands: return L10n.text("settings.category.commands")
        case .tabRecords: return L10n.text("settings.category.constraints")
        case .experimental: return L10n.text("settings.category.experimental")
        }
    }
}

enum SettingsScrollGeometry {
    static func topOrigin(
        documentBounds: CGRect,
        viewportBounds: CGRect,
        isFlipped: Bool
    ) -> CGPoint {
        CGPoint(
            x: documentBounds.minX,
            y: isFlipped
                ? documentBounds.minY
                : max(
                    documentBounds.maxY - viewportBounds.height,
                    documentBounds.minY
                )
        )
    }
}

final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    var gestureRegistrationPending: (() -> Bool)?
    static func ownsInput(_ window: NSWindow?) -> Bool {
        window?.windowController is SettingsWindowController ||
            window?.windowController is InitialSetupWindowController
    }

    var onShortcutRecordingChange: ((Bool) -> Void)?
    var onVisibilityChange: ((Bool) -> Void)?
    var onConstraintMeasurementWillBegin: ((String) -> Bool)?
    var onConstraintMeasurementDidEnd: (() -> Void)?
    var onMissionControlPreviewMemoryLimitChange: ((Int) -> Void)?
    var onMissionControlPreviewCacheClear: (() -> Void)?
    var onMissionControlGroupMigrationRuntimeStatusRequest:
        (() -> GroupSpaceMigrationRuntimeStatus?)?
    var onLanguageApply: ((AppLanguage) -> Bool)?
    private var groupPreviewLabels: [NSTextField] = []
    private var groupMigrationLabels: [NSTextField] = []
    private var dwellLabels: [NSTextField] = []
    private var gestureLabels: [NSTextField] = []
    private weak var cursorDistanceTitle: NSTextField?

    private let settings: AppSettings
    private let capturePreflight: () -> Bool
    private let experimentalWorkspaceSettings = ExperimentalWorkspaceSettings.shared
    private let scrollView = NSScrollView()
    private let settingsDocumentView = FlippedSettingsDocumentView()
    private let navigation = NSTableView()
    private let heading = NSTextField.primaryLabel("")
    private var categoryViews: [SettingsCategory: NSView] = [:]
    private var categoryContentConstraints: [NSLayoutConstraint] = []
    var canEditAppManagement: (() -> Bool)?
    var onShowGuide: ((SetupPanel) -> Void)?
    var onResetState: (() -> Void)?
    private let controlStatus = NSTextField.primaryLabel("")
    private let captureStatus = NSTextField.primaryLabel("")
    var onInputRestrictionsChanged: (() -> Void)?
    private var expandedApps = Set<AppConstraintIdentity>()
    private var updateAppRows: [AppConstraintIdentity: (AppConstraintRecord) -> Void] = [:]
    var onAppExclusionsChanged: (() -> Void)?
    var onRemoval: ((AppRemovalChoice) -> Void)?
    private var informationWindow: InitialSetupWindowController?
    private var selectedCategory: SettingsCategory = .general
    private var recordingAction: ShortcutAction?
    private var keyMonitor: Any?
    private var shortcutButtons: [ShortcutAction: NSButton] = [:]
    private var clearButtons: [ShortcutAction: NSButton] = [:]
    private let modePopup = NSPopUpButton()
    private let stylePopup = NSPopUpButton()
    private let modeDetail = NSTextField(wrappingLabelWithString: "")
    private let styleDetail = NSTextField(wrappingLabelWithString: "")
    private let linkedResizeOptionsStack = NSStackView()
    private let launchCheckbox = SettingsSwitch(title: L10n.text("settings.general.launch_at_login"), target: nil, action: nil)
    private let windowPreviewsCheckbox = SettingsSwitch(title: L10n.text("settings.general.show_window_previews"), target: nil, action: nil)
    private let languagePopup = NSPopUpButton()
    private lazy var applyLanguageButton = NSButton(
        title: L10n.text("settings.language.apply_restart"),
        target: self,
        action: #selector(applyLanguage)
    )
    private var pendingLanguage = L10n.language
    private let missionControlGroupMigrationCheckbox = SettingsSwitch(title: L10n.text("settings.experimental.group_migration.checkbox"), target: nil, action: nil)
    private let missionControlGroupMigrationRuntimeStatus = NSTextField.primaryLabel(L10n.text("settings.experimental.api_status.pending")
    )
    private let restoreSizeOnMoveCheckbox = SettingsSwitch(title: L10n.text("settings.general.restore_size.checkbox"), target: nil, action: nil)
    private let linkedResizeCheckbox = SettingsSwitch(title: L10n.text("settings.general.linked_resize.checkbox"), target: nil, action: nil)
    private let raiseConnectedWindowsOnClickCheckbox = SettingsSwitch(title: L10n.text("settings.general.raise_group.checkbox"), target: nil, action: nil)
    private let resizeCursorAdornmentCheckbox = SettingsSwitch(title: L10n.text("settings.general.resize_cursor.checkbox"), target: nil, action: nil)
    private let resizeCursorAdornmentDistanceSlider = NSSlider()
    private let resizeCursorAdornmentDistanceValue = NSTextField.primaryLabel("")
    private let edgeThresholdSlider = NSSlider()
    private let edgeThresholdValue = NSTextField.primaryLabel("")
    private let cornerBandSlider = NSSlider()
    private let cornerBandValue = NSTextField.primaryLabel("")
    private let sideDwellExpansionCheckbox = SettingsSwitch(title: L10n.text("settings.general.side_dwell.checkbox"), target: nil, action: nil)
    private let sideDwellDurationSlider = NSSlider()
    private let sideDwellDurationValue = NSTextField.primaryLabel("")
    private let missionControlLatestPreviewCheckbox = SettingsSwitch(title: L10n.text("settings.experimental.latest_preview.checkbox"), target: nil, action: nil)
    private let assistLayoutSwitchingCheckbox = SettingsSwitch(title: L10n.text("settings.general.assist.checkbox"), target: nil, action: nil)
    private let workspaceEdgeDelayStatus = NSTextField.primaryLabel(L10n.text("settings.experimental.workspace.status.checking")
    )
    private lazy var delayWorkspaceEdgeButton = NSButton(
        title: L10n.text("settings.experimental.workspace.delay_button"),
        target: self,
        action: #selector(applyWorkspaceEdgeDelay)
    )
    private lazy var resetWorkspaceEdgeButton = NSButton(
        title: L10n.text("common.restore_defaults"),
        target: self,
        action: #selector(resetWorkspaceEdgeDelay)
    )
    private let previewMemoryLimitSlider = NSSlider()
    private let previewMemoryLimitValue = NSTextField.primaryLabel("")
    private lazy var clearPreviewCacheButton = NSButton(
        title: L10n.text("settings.experimental.preview.clear_cache"),
        target: self,
        action: #selector(clearMissionControlPreviewCache)
    )
    private let constraintRegistry: AppConstraintRegistry
    private let constraintIdentityResolver = AppConstraintIdentityResolver()
    private let constraintWindowService = AXWindowService()
    private lazy var constraintMeasurementEngine = ConstraintMeasurementEngine(
        windowService: constraintWindowService
    )
    private let constraintMeasurementProgressPanel =
        ConstraintMeasurementProgressPanel()
    private let constraintPromptCheckbox = SettingsSwitch(title: L10n.text("settings.constraints.confirm_new"), target: nil, action: nil)
    private let appManagementHeader = NSStackView()
    private weak var removalDialog: NSAlert?
    private var selectingApps = false
    private var selectedApps = Set<AppConstraintIdentity>()
    private let confirmAppDeletion = NSButton()
    private let constraintRecordsStack = NSStackView()
    private var constraintIdentitiesByControlID: [String: AppConstraintIdentity] = [:]
    private var constraintMeasurementInProgress = false
    private var constraintMeasurementOperationActive = false

    init(constraintRegistry: AppConstraintRegistry = .shared, settings: AppSettings = .shared,
         capturePreflight: @escaping () -> Bool = CGPreflightScreenCaptureAccess) {
        self.settings = settings
        self.capturePreflight = capturePreflight
        self.constraintRegistry = constraintRegistry
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 880, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let toolbar = NSToolbar(identifier: "SettingsWindowControls")
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.backgroundColor = .controlBackgroundColor
        window.title = L10n.text("settings.window.title")
        window.collectionBehavior.insert(.fullScreenNone)
        window.center()
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(refreshPermissions),
                                               name: NSApplication.didBecomeActiveNotification, object: NSApp)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshPreviewActivity),
                                               name: NSApplication.didBecomeActiveNotification, object: NSApp)
        NotificationCenter.default.addObserver(self, selector: #selector(stopPreview),
                                               name: NSApplication.didResignActiveNotification, object: NSApp)
        buildUI()
        refreshPermissions()
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // A user dismissal cancels restoration. App termination skips this delegate call.
        RecordingReturn.general.clear()
        return true
    }

    func windowWillClose(_ notification: Notification) {
        scrollGeneration += 1
        navigationRing?.removeFromSuperlayer()
        selectingApps = false
        selectedApps.removeAll()
        setPreviewActive(false)
        previewPanel.subviews.forEach { $0.removeFromSuperview() }
        previewHost = nil
        informationWindow?.close()
        finishRecording()
        constraintMeasurementProgressPanel.dismiss()
        if constraintMeasurementOperationActive {
            constraintMeasurementEngine.cancel { [weak self] _ in
                guard let self else { return }
                self.constraintMeasurementOperationActive = false
                self.constraintMeasurementInProgress = false
                self.onConstraintMeasurementDidEnd?()
            }
        } else if constraintMeasurementInProgress {
            constraintMeasurementInProgress = false
            refreshConstraintRecords()
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window?.isVisible != true else { return }
            self.onVisibilityChange?(false)
        }
    }

    @objc private func refreshPreviewActivity() {
        guard let window else { return }
        setPreviewActive(NSApp.isActive && !NSApp.isHidden && window.isKeyWindow && window.isVisible &&
                         !window.isMiniaturized && window.occlusionState.contains(.visible))
    }

    @objc private func stopPreview() {
        setPreviewActive(false)
    }

    func windowDidBecomeKey(_ notification: Notification) { refreshPreviewActivity() }

    func windowDidChangeOcclusionState(_ notification: Notification) { refreshPreviewActivity() }

    func windowDidResignKey(_ notification: Notification) {
        stopPreview()
        if recordingAction != nil { finishRecording() }
    }

    func windowDidMiniaturize(_ notification: Notification) {
        setPreviewActive(false)
        if recordingAction != nil { finishRecording() }
        onVisibilityChange?(false)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        refreshPreviewActivity()
        onVisibilityChange?(true)
    }

    private let displayRatios = NSStackView()
    private let gestureToggle = SettingsSwitch(title: L10n.text("settings.gesture.snap"), target: nil, action: nil)

    private let gestureMaximizeToggle = SettingsSwitch(title: L10n.text("settings.gesture.maximize"), target: nil, action: nil)

    func refreshGestureOptions() {
        let settings = AppSettings.shared
        for label in gestureLabels { label.alphaValue = settings.gestureSnapEnabled ? 1 : 0.45 }
        shortcutButtons[.toggleSplitLock]?.isEnabled = settings.shortcutAvailable(.toggleSplitLock)
        splitLockCheckbox?.isEnabled = settings.gestureSnapEnabled
        reassignmentToggle?.isEnabled = settings.canReassignByGesture
        reassignmentToggle?.state = settings.gestureReassignmentEnabled ? .on : .off
        reassignmentNote?.alphaValue = settings.canReassignByGesture ? 1 : 0.45
        splitLockCheckbox?.state = settings.splitLockEnabled ? .on : .off
        gestureToggle.state = settings.gestureSnapEnabled ? .on : .off
        gestureMaximizeToggle.isEnabled = settings.gestureSnapEnabled
        gestureMaximizeToggle.state = settings.maximizeOnUpwardGesture ? .on : .off
    }

    @objc private func changeGestureMaximize() {
        guard AppSettings.shared.gestureSnapEnabled else { return }
        AppSettings.shared.maximizeOnUpwardGesture = gestureMaximizeToggle.state == .on
    }

    @objc private func refreshDisplayRatios() {
        for row in displayRatios.arrangedSubviews { row.removeFromSuperview() }
        for screen in NSScreen.screens {
            guard let key = DefaultSplitRatio.displayKey(screen) else { continue }
            let editor = DisplaySplitRatioView(screen: screen, key: key)
            if !displayRatios.arrangedSubviews.isEmpty {
                let divider = NSBox()
                divider.boxType = .separator
                displayRatios.addArrangedSubview(divider)
                divider.widthAnchor.constraint(equalTo: displayRatios.widthAnchor).isActive = true
            }
            displayRatios.addArrangedSubview(editor)
            editor.widthAnchor.constraint(equalTo: displayRatios.widthAnchor).isActive = true
        }
    }

    @objc private func changeGroupSubdivision(_ sender: NSSwitch) {
        AppSettings.shared.groupSubdivisionEnabled = sender.state == .on
    }

    private weak var reassignmentToggle: SettingsSwitch?
    private weak var reassignmentNote: NSTextField?
    @objc private func changeReassignment(_ sender: NSSwitch) {
        guard AppSettings.shared.canReassignByGesture else { return }
        AppSettings.shared.gestureReassignmentEnabled = sender.state == .on
    }
    private weak var splitLockCheckbox: SettingsSwitch?
    @objc private func changeSplitLock(_ sender: NSSwitch) {
        guard AppSettings.shared.gestureSnapEnabled else { return }
        AppSettings.shared.splitLockEnabled = sender.state == .on
        refreshGestureOptions()
    }

    @objc private func changeOccupiedReplacement(_ sender: NSSwitch) {
        AppSettings.shared.occupiedReplacementEnabled = sender.state == .on
    }

    @objc private func changeGesture() {
        let requested = gestureToggle.state == .on
        AppSettings.shared.gestureSnapEnabled = requested
        refreshGestureOptions()
        if requested && gestureRegistrationPending?() == true {
            let alert = NSAlert()
            alert.messageText = L10n.text(WindowControlPermissionText.gestureUnavailable)
            alert.runModal()
        }
    }

    private func showPanel(_ panel: SetupPanel) {
        guard !constraintMeasurementOperationActive else { return }
        if SetupGuide.supported(on: ProcessInfo.processInfo.operatingSystemVersion), let onShowGuide {
            onShowGuide(panel)
        } else {
            if panel == .recording && !CGPreflightScreenCaptureAccess() { RecordingReturn.general.save() }
            if !NSWorkspace.shared.open(panel.url), panel == .recording { RecordingReturn.general.clear() }
        }
    }

    @objc private func openControl() { showPanel(.control) }
    @objc private func openRecording() { showPanel(.recording) }
    @objc private func desktopGuide() { showPanel(.desktop) }
    @objc private func resetState() { onResetState?() }

    @objc private func refreshPermissions() {
        launchCheckbox.state = settings.launchAtLogin ? .on : .off
        controlStatus.stringValue = L10n.text(AXIsProcessTrusted() ? "guide.allowed" : "guide.unknown")
        updateCaptureControls(allowed: capturePreflight())
    }

    private func updateCaptureControls(allowed: Bool) {
        captureStatus.stringValue = L10n.text(allowed ? "guide.allowed" : "guide.unknown")
        // Mask the saved choice while unavailable. Only the permission row opens Settings.
        windowPreviewsCheckbox.isEnabled = allowed
        windowPreviewsCheckbox.state = allowed && settings.windowPreviewsEnabled ? .on : .off
    }

    func show(destination: SettingsDestination? = nil) {
        refreshPermissions()
        refreshDisplayRatios()
        pendingLanguage = L10n.language
        refresh()
        refreshExperimentalWorkspaceState()
        onVisibilityChange?(true)
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        if let destination { navigate(to: destination) }
        showWindow(nil)
        refreshPreviewActivity()
        NSApplication.shared.activate(ignoringOtherApps: true)
        if destination == nil { positionScrollViewAtTop() }
    }

    private var guideRows: [GuideTopic: (row: SettingsRow, section: GuideSection)] = [:]
    private var guideGroups: [GuideSection: GuideSectionStack] = [:]
    private var guideReturnTopic: GuideTopic?
    private let guideReturn = NSButton()
    private let guideBar = NSSegmentedControl()

    @objc private func returnToGuide() {
        if let guideReturnTopic { navigate(to: .topic(guideReturnTopic)) }
    }
    private var scrollGeneration = 0
    private var navigating = false
    private weak var navigationRing: CALayer?
    private var linkedPointer: CGPoint?

    private func makeOperationsGuide() {
        guideBar.trackingMode = .selectOne
        guideBar.segmentStyle = .roundRect
        guideBar.segmentDistribution = .fill
        guideBar.segmentCount = GuideSection.allCases.count
        guideBar.font = .systemFont(ofSize: 13, weight: .medium)
        guideBar.setAccessibilityLabel(SettingsCategory.guide.title)
        guideBar.target = self
        guideBar.action = #selector(changeGuideSection)
        for (i, section) in GuideSection.allCases.enumerated() {
            guideBar.setLabel(section.title, forSegment: i)
            let group = GuideSectionStack()
            for topic in section.topics {
                let index = previewItems.count
                let title = GuideButton(title: topic.title) { [weak self] in self?.displayPreview(index) }
                group.addArrangedSubview(title)
                group.addArrangedSubview(note(topic.detailKey))
                let links = topic.links.map { destination in
                    GuideButton(title: destination.label + "  ›", link: true) { [weak self] in
                        guard let self else { return }
                        self.guideReturnTopic = topic
                        self.navigate(to: destination)
                        self.guideReturn.isHidden = destination.category == .guide
                    }
                }
                if !links.isEmpty {
                    let line = NSStackView(views: links)
                    line.spacing = 18
                    group.addArrangedSubview(line)
                }
                demo(.guide(topic), title: topic.title, from: title, in: group)
                guideRows[topic] = (previewItems[index].anchor, section)
            }
            styleSettingGroups(group)
            guideGroups[section] = group
        }
        guideBar.selectedSegment = 0
    }

    @objc private func changeGuideSection() {
        guard GuideSection.allCases.indices.contains(guideBar.selectedSegment) else { return }
        showSettingsCategory(.guide, resetScroll: true)
        linkedPointer = NSEvent.mouseLocation
    }

    func navigate(to destination: SettingsDestination) {
        guard let row = rows.firstIndex(where: { $0.1 == destination.category }) else { return }
        finishRecording()
        if case .topic(let topic) = destination, let section = guideRows[topic]?.section,
           let index = GuideSection.allCases.firstIndex(of: section) {
            guideBar.selectedSegment = index
        }
        if case .topic(let topic) = destination, selectedCategory == .guide,
           guideRows[topic]?.row.isDescendant(of: settingsDocumentView) == true {
            navigationRing?.removeFromSuperlayer()
        } else {
            navigating = true
            navigation.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            navigation.scrollRowToVisible(row)
            navigating = false
            showSettingsCategory(destination.category, resetScroll: false)
        }
        let target: NSView?
        switch destination {
        case .page: target = nil
        case .topic(let topic): target = guideRows[topic]?.row
        case .command(let action): target = shortcutButtons[action]
        case .edges: target = edgeThresholdSlider
        case .previews: target = windowPreviewsCheckbox
        case .linked: target = linkedResizeCheckbox
        case .assist: target = assistLayoutSwitchingCheckbox
        }
        guard let target else { positionScrollViewAtTop(); return }
        linkedPointer = NSEvent.mouseLocation
        let index = previewItems.firstIndex { target === $0.anchor || target.isDescendant(of: $0.anchor) }
        if let index { displayPreview(index) }
        let anchor = index.map { previewItems[$0].anchor as NSView } ?? target
        scrollGeneration += 1
        let generation = scrollGeneration
        DispatchQueue.main.async { [weak self, weak anchor] in
            guard let self, generation == self.scrollGeneration, let anchor,
                  anchor.isDescendant(of: self.settingsDocumentView) else { return }
            self.window?.contentView?.layoutSubtreeIfNeeded()
            let rect = anchor.convert(anchor.bounds, to: self.settingsDocumentView)
            self.settingsDocumentView.scrollToVisible(rect.insetBy(dx: 0, dy: -8))
            if case .topic = destination { return }
            let ring = CALayer()
            self.navigationRing = ring
            ring.frame = rect.insetBy(dx: -3, dy: -2)
            ring.borderWidth = 2
            ring.cornerRadius = 8
            ring.borderColor = NSColor.controlAccentColor.cgColor
            self.settingsDocumentView.wantsLayer = true
            self.settingsDocumentView.layer?.addSublayer(ring)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { ring.removeFromSuperlayer() }
        }
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }

        let sidebar = SettingsSidebar()
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(sidebar)

        let sidebarTitle = NSTextField.primaryLabel(SettingsTitleFont.title)
        sidebarTitle.font = SettingsTitleFont.font
        sidebarTitle.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(sidebarTitle)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let versionLabel = NSTextField(labelWithString: version ?? L10n.text("common.development"))
        versionLabel.font = .systemFont(ofSize: 11)
        versionLabel.textColor = .secondaryLabelColor
        versionLabel.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(versionLabel)
        let list = NSScrollView()
        list.translatesAutoresizingMaskIntoConstraints = false
        for pane in [list, scrollView] {
            pane.automaticallyAdjustsContentInsets = false
            pane.contentInsets = .init()
            pane.verticalScrollElasticity = .none
            pane.horizontalScrollElasticity = .none
        }
        list.drawsBackground = false
        list.hasVerticalScroller = true
        list.autohidesScrollers = true
        sidebar.addSubview(list)
        let column = NSTableColumn(identifier: .init("category"))
        navigation.addTableColumn(column)
        navigation.headerView = nil
        navigation.style = .sourceList
        navigation.floatsGroupRows = false
        navigation.rowHeight = 36
        navigation.backgroundColor = .clear
        navigation.allowsEmptySelection = false
        navigation.delegate = self
        navigation.dataSource = self
        list.documentView = navigation

        heading.font = .systemFont(ofSize: 21, weight: .semibold)
        heading.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(heading)
        guideReturn.translatesAutoresizingMaskIntoConstraints = false
        guideReturn.isHidden = true
        guideReturn.title = L10n.text("operations.title")
        guideReturn.image = NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: nil)
        guideReturn.imagePosition = .imageLeading
        guideReturn.bezelStyle = .rounded
        guideReturn.target = self
        guideReturn.action = #selector(returnToGuide)
        content.addSubview(guideReturn)
        NSLayoutConstraint.activate([
            guideReturn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            guideReturn.centerYAnchor.constraint(equalTo: heading.centerYAnchor)
        ])
        previewPanel.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(previewPanel)
        previewHeight = previewPanel.heightAnchor.constraint(equalToConstant: 0)
        previewHeight.isActive = true
        guideBar.translatesAutoresizingMaskIntoConstraints = false
        guideBar.isHidden = true
        content.addSubview(guideBar)
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        content.addSubview(scrollView)
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: content.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 206),
            versionLabel.leadingAnchor.constraint(equalTo: sidebarTitle.trailingAnchor, constant: 6),
            versionLabel.firstBaselineAnchor.constraint(equalTo: sidebarTitle.firstBaselineAnchor),
            sidebarTitle.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 21),
            sidebarTitle.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 55),
            list.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            list.topAnchor.constraint(equalTo: sidebarTitle.bottomAnchor, constant: 3),
            list.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),
            heading.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: 20),
            heading.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            heading.topAnchor.constraint(equalTo: content.topAnchor, constant: 25),
            scrollView.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            previewPanel.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 10),
            previewPanel.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            previewPanel.trailingAnchor.constraint(equalTo: heading.trailingAnchor),
            guideBar.leadingAnchor.constraint(equalTo: previewPanel.leadingAnchor),
            guideBar.trailingAnchor.constraint(equalTo: previewPanel.trailingAnchor),
            guideBar.bottomAnchor.constraint(equalTo: previewPanel.bottomAnchor, constant: -6),
            scrollView.topAnchor.constraint(equalTo: previewPanel.bottomAnchor),
            scrollView.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])

        settingsDocumentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = settingsDocumentView
        NSLayoutConstraint.activate([
            settingsDocumentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            settingsDocumentView.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.contentView.heightAnchor)
        ])

        makeOperationsGuide()
        categoryViews = [
            .general: makeGeneralSettingsView(),
            .movement: makeMovementSettingsView(),
            .resize: makeResizeSettingsView(),
            .gesture: makeGestureSettingsView(),
            .detection: makeDetectionSettingsView(),

            .ratios: makeRatioSettingsView(),
            .commands: makeCommandSettingsView(),
            .tabRecords: makeTabRecordSettingsView(),
            .experimental: makeExperimentalSettingsView()
        ]
        categoryViews.values.forEach(styleSettingGroups)
        navigation.reloadData()
        navigation.selectRowIndexes(IndexSet(integer: rows.firstIndex { $0.1 == selectedCategory } ?? 1), byExtendingSelection: false)
        showSettingsCategory(selectedCategory, resetScroll: false)
    }

    private func makeSettingsStack() -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        return stack
    }

    private func note(_ key: String) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: L10n.text(key))
        field.textColor = .secondaryLabelColor
        field.font = .systemFont(ofSize: 12)
        return field
    }

    private func makeRatioSettingsView() -> NSView {
        let stack = makeSettingsStack()
        displayRatios.orientation = .vertical
        displayRatios.alignment = .leading
        displayRatios.spacing = 8
        stack.addArrangedSubview(displayRatios)
        displayRatios.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        stack.addArrangedSubview(note("settings.ratio.disconnected"))
        refreshDisplayRatios()
        NotificationCenter.default.addObserver(self, selector: #selector(refreshDisplayRatios),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        return stack
    }

    private func makeGeneralSettingsView() -> NSView {
        let page = makeSettingsStack()
        page.spacing = 16

        func group() -> NSStackView {
            let stack = makeSettingsStack()
            page.addArrangedSubview(stack)
            stack.widthAnchor.constraint(equalTo: page.widthAnchor).isActive = true
            return stack
        }

        func button(_ key: String, _ action: Selector) -> NSButton {
            let button = NSButton(title: L10n.text(key), target: self, action: action)
            button.bezelStyle = .rounded
            return button
        }

        func addRow(to stack: NSStackView, title: String, controls: [NSView], detail: String? = nil) {
            let label = NSTextField.primaryLabel(L10n.text(title))
            label.font = .systemFont(ofSize: 13, weight: .medium)
            let line = NSStackView()
            line.alignment = .centerY
            line.addArrangedSubview(label)
            line.addArrangedSubview(NSView())
            let actions = NSStackView(views: controls)
            actions.alignment = .centerY
            actions.spacing = 10
            line.addArrangedSubview(actions)
            actions.setContentHuggingPriority(.required, for: .horizontal)
            stack.addArrangedSubview(line)
            if let detail { stack.addArrangedSubview(note(detail)) }
            let row = groupRows(from: line, in: stack)
            line.widthAnchor.constraint(equalTo: row.widthAnchor,
                constant: -(row.edgeInsets.left + row.edgeInsets.right)).isActive = true
        }

        let preferences = group()
        launchCheckbox.target = self
        launchCheckbox.action = #selector(toggleLaunchAtLogin)
        preferences.addArrangedSubview(launchCheckbox)
        groupRows(from: launchCheckbox, in: preferences)

        windowPreviewsCheckbox.target = self
        windowPreviewsCheckbox.action = #selector(toggleWindowPreviews)
        preferences.addArrangedSubview(windowPreviewsCheckbox)
        preferences.addArrangedSubview(note("settings.general.preview_note"))
        groupRows(from: windowPreviewsCheckbox, in: preferences)

        languagePopup.removeAllItems()
        for language in AppLanguage.allCases {
            languagePopup.addItem(withTitle: language.displayName)
            languagePopup.lastItem?.representedObject = language.rawValue
        }
        languagePopup.target = self
        languagePopup.action = #selector(changeLanguageSelection)
        languagePopup.setAccessibilityLabel(L10n.text("settings.language.title"))
        languagePopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        applyLanguageButton.bezelStyle = .rounded
        addRow(to: preferences, title: "settings.language.title", controls: [languagePopup, applyLanguageButton],
               detail: "settings.language.note")

        let permissions = group()
        for (title, status, action) in [
            ("settings.general.control", controlStatus, #selector(openControl)),
            ("guide.capture", captureStatus, #selector(openRecording))
        ] {
            status.textColor = .secondaryLabelColor
            status.font = .systemFont(ofSize: 12)
            let open = button("guide.open", action)
            open.setAccessibilityLabel(L10n.text(title) + " — " + open.title)
            addRow(to: permissions, title: title, controls: [status, open])
        }
        if SetupGuide.supported(on: ProcessInfo.processInfo.operatingSystemVersion) {
            let desktop = button("guide.open", #selector(desktopGuide))
            desktop.setAccessibilityLabel(L10n.text("guide.desktop") + " — " + desktop.title)
            addRow(to: permissions, title: "guide.desktop", controls: [desktop])
        }

        let management = group()
        addRow(to: management, title: "guide.recovery",
               controls: [button("menu.reset_state", #selector(resetState))], detail: "guide.reset")
        addRow(to: management, title: "settings.section.management", controls: [
            button("information.title", #selector(showAppInformation)), button("cleanup.button", #selector(showRemoval))
        ])
        for stack in [preferences, permissions, management] {
            for case let row as SettingsRow in stack.arrangedSubviews {
                row.edgeInsets.top = 12
                row.edgeInsets.bottom = 12
            }
        }
        return page
    }

    private func makeMovementSettingsView() -> NSView {
        let stack = makeSettingsStack()
        let replacement = SettingsSwitch(title: L10n.text("settings.replace.occupied"),
            target: self, action: #selector(changeOccupiedReplacement(_:)))
        replacement.state = AppSettings.shared.occupiedReplacementEnabled ? .on : .off
        stack.addArrangedSubview(replacement)
        stack.setCustomSpacing(4, after: replacement)
        stack.addArrangedSubview(note("settings.replace.note"))
        demo(.replace, title: replacement.title, from: replacement, in: stack)
        let subdivision = SettingsSwitch(title: L10n.text("settings.subdivide.title"),
            target: self, action: #selector(changeGroupSubdivision(_:)))
        subdivision.state = AppSettings.shared.groupSubdivisionEnabled ? .on : .off
        stack.addArrangedSubview(subdivision)
        stack.setCustomSpacing(4, after: subdivision)
        stack.addArrangedSubview(note("settings.subdivide.note"))
        demo(.subdivide, title: subdivision.title, from: subdivision, in: stack)
        restoreSizeOnMoveCheckbox.target = self
        restoreSizeOnMoveCheckbox.action = #selector(toggleRestoreSizeOnMove)
        stack.addArrangedSubview(restoreSizeOnMoveCheckbox)
        stack.setCustomSpacing(4, after: restoreSizeOnMoveCheckbox)
        stack.addArrangedSubview(note("settings.general.restore_size.note"))
        demo(.restore, title: restoreSizeOnMoveCheckbox.title, from: restoreSizeOnMoveCheckbox, in: stack)
        assistLayoutSwitchingCheckbox.target = self
        assistLayoutSwitchingCheckbox.action = #selector(
            toggleAssistLayoutSwitching
        )
        stack.addArrangedSubview(assistLayoutSwitchingCheckbox)
        stack.setCustomSpacing(4, after: assistLayoutSwitchingCheckbox)
        let assistLayoutNote = NSTextField(
            wrappingLabelWithString: L10n.text("settings.general.assist.note")
        )
        assistLayoutNote.textColor = .secondaryLabelColor
        assistLayoutNote.maximumNumberOfLines = 0
        stack.addArrangedSubview(assistLayoutNote)
        demo(.guide(.option), title: assistLayoutSwitchingCheckbox.title, from: assistLayoutSwitchingCheckbox, in: stack)
        return stack
    }

    private func makeResizeSettingsView() -> NSView {
        let stack = makeSettingsStack()
        linkedResizeCheckbox.target = self
        linkedResizeCheckbox.action = #selector(toggleLinkedResize)
        stack.addArrangedSubview(linkedResizeCheckbox)
        stack.setCustomSpacing(4, after: linkedResizeCheckbox)
        let linkedResizeNote = NSTextField(
            wrappingLabelWithString: L10n.text("settings.general.linked_resize.note")
        )
        linkedResizeNote.textColor = .secondaryLabelColor
        linkedResizeNote.maximumNumberOfLines = 0
        stack.addArrangedSubview(linkedResizeNote)
        demo(.resize(""), title: linkedResizeCheckbox.title, from: linkedResizeCheckbox, in: stack)

        linkedResizeOptionsStack.orientation = .vertical
        linkedResizeOptionsStack.alignment = .leading
        linkedResizeOptionsStack.spacing = 0

        raiseConnectedWindowsOnClickCheckbox.target = self
        raiseConnectedWindowsOnClickCheckbox.action = #selector(toggleRaiseConnectedWindowsOnClick)
        linkedResizeOptionsStack.addArrangedSubview(raiseConnectedWindowsOnClickCheckbox)
        linkedResizeOptionsStack.setCustomSpacing(4, after: raiseConnectedWindowsOnClickCheckbox)
        let raiseConnectedWindowsOnClickNote = NSTextField(
            wrappingLabelWithString: L10n.text("settings.general.raise_group.note")
        )
        raiseConnectedWindowsOnClickNote.textColor = .secondaryLabelColor
        raiseConnectedWindowsOnClickNote.maximumNumberOfLines = 0
        linkedResizeOptionsStack.addArrangedSubview(raiseConnectedWindowsOnClickNote)
        demo(.raise, title: raiseConnectedWindowsOnClickCheckbox.title, from: raiseConnectedWindowsOnClickCheckbox, in: linkedResizeOptionsStack)

        let styleDescriptions: [(LinkedResizePresentationStyle, String, String)] = [
            (
                .mac,
                L10n.text("settings.general.resize_style.mac.title"),
                L10n.text("settings.general.resize_style.mac.detail")
            ),
            (
                .windows,
                L10n.text("settings.general.resize_style.windows.title"),
                L10n.text("settings.general.resize_style.windows.detail")
            ),
            (
                .combined,
                L10n.text("settings.general.resize_style.combined.title"),
                L10n.text("settings.general.resize_style.combined.detail")
            )
        ]
        for (value, title, detail) in styleDescriptions {
            stylePopup.addItem(withTitle: title)
            stylePopup.lastItem?.representedObject = value.rawValue
            stylePopup.lastItem?.toolTip = detail
        }
        addResizeMenu(stylePopup, title: L10n.text("settings.general.resize_style.title"), detail: styleDetail,
                      action: #selector(changeLinkedResizePresentationStyle(_:)), preview: "selectedStyle")
        resizeCursorAdornmentCheckbox.target = self
        resizeCursorAdornmentCheckbox.action = #selector(
            toggleResizeCursorAdornment
        )
        linkedResizeOptionsStack.addArrangedSubview(resizeCursorAdornmentCheckbox)
        linkedResizeOptionsStack.setCustomSpacing(4, after: resizeCursorAdornmentCheckbox)
        let resizeCursorAdornmentNote = NSTextField(
            wrappingLabelWithString: L10n.text("settings.general.resize_cursor.note")
        )
        resizeCursorAdornmentNote.textColor = .secondaryLabelColor
        resizeCursorAdornmentNote.font = .systemFont(ofSize: 11)
        resizeCursorAdornmentNote.maximumNumberOfLines = 0
        linkedResizeOptionsStack.addArrangedSubview(resizeCursorAdornmentNote)
        demo(.resize("cursor"), title: resizeCursorAdornmentCheckbox.title, from: resizeCursorAdornmentCheckbox, in: linkedResizeOptionsStack)

        let resizeCursorAdornmentDistanceTitle = NSTextField.primaryLabel(L10n.text("settings.general.resize_cursor.distance")
        )
        cursorDistanceTitle = resizeCursorAdornmentDistanceTitle
        resizeCursorAdornmentDistanceTitle.font = .systemFont(ofSize: 13, weight: .medium)
        linkedResizeOptionsStack.addArrangedSubview(resizeCursorAdornmentDistanceTitle)
        linkedResizeOptionsStack.setCustomSpacing(4, after: resizeCursorAdornmentDistanceTitle)
        resizeCursorAdornmentDistanceSlider.minValue = AppSettings
            .resizeCursorAdornmentDistanceRange.lowerBound
        resizeCursorAdornmentDistanceSlider.maxValue = AppSettings
            .resizeCursorAdornmentDistanceRange.upperBound
        resizeCursorAdornmentDistanceSlider.numberOfTickMarks = 9
        resizeCursorAdornmentDistanceSlider.allowsTickMarkValuesOnly = false
        resizeCursorAdornmentDistanceSlider.widthAnchor.constraint(
            equalToConstant: 260
        ).isActive = true
        resizeCursorAdornmentDistanceSlider.target = self
        resizeCursorAdornmentDistanceSlider.action = #selector(
            changeResizeCursorAdornmentDistance
        )
        let resizeCursorAdornmentDistanceStack = NSStackView(
            views: [resizeCursorAdornmentDistanceSlider, resizeCursorAdornmentDistanceValue]
        )
        resizeCursorAdornmentDistanceStack.orientation = .horizontal
        resizeCursorAdornmentDistanceStack.alignment = .centerY
        resizeCursorAdornmentDistanceStack.spacing = 10
        linkedResizeOptionsStack.addArrangedSubview(resizeCursorAdornmentDistanceStack)
        demo(.resize("cursor"), title: resizeCursorAdornmentDistanceTitle.stringValue, from: resizeCursorAdornmentDistanceTitle, in: linkedResizeOptionsStack)
        resizeCursorAdornmentDistanceSlider.isContinuous = true

        let modeDescriptions: [(LinkedResizeDisplayMode, String, String)] = [
            (.lightweight, L10n.text("settings.general.drag_display.lightweight.title"), L10n.text("settings.general.drag_display.lightweight.detail")),
            (.mainOnly, L10n.text("settings.general.drag_display.standard.title"), L10n.text("settings.general.drag_display.standard.detail")),
            (.allWindows, L10n.text("settings.general.drag_display.all.title"), L10n.text("settings.general.drag_display.all.detail"))
        ]
        for (value, title, detail) in modeDescriptions {
            modePopup.addItem(withTitle: title)
            modePopup.lastItem?.representedObject = value.rawValue
            modePopup.lastItem?.toolTip = detail
        }
        addResizeMenu(modePopup, title: L10n.text("settings.general.drag_display.title"), detail: modeDetail,
                      action: #selector(changeLinkedResizeDisplayMode(_:)), preview: "selectedMode")
        stack.addArrangedSubview(linkedResizeOptionsStack)
        linkedResizeOptionsStack.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        return stack
    }

    private func makeGestureSettingsView() -> NSView {
        let stack = makeSettingsStack()
        gestureToggle.target = self
        gestureToggle.action = #selector(changeGesture)
        stack.addArrangedSubview(gestureToggle)
        stack.setCustomSpacing(4, after: gestureToggle)
        stack.addArrangedSubview(note("settings.gesture.note"))
        demo(.eightWay, title: gestureToggle.title, from: gestureToggle, in: stack)
        gestureMaximizeToggle.target = self
        gestureMaximizeToggle.action = #selector(changeGestureMaximize)
        stack.addArrangedSubview(gestureMaximizeToggle)
        let maximizeNote = note("settings.gesture.maximize.note")
        gestureLabels.append(maximizeNote)
        stack.addArrangedSubview(maximizeNote)
        demo(.snap(CGRect(x: 0.03, y: 0.07, width: 0.94, height: 0.86)), title: gestureMaximizeToggle.title, from: gestureMaximizeToggle, in: stack)
        let lock = SettingsSwitch(title: L10n.text("settings.split_lock"), target: self,
                            action: #selector(changeSplitLock(_:)))
        splitLockCheckbox = lock
        stack.addArrangedSubview(lock)
        stack.setCustomSpacing(4, after: lock)
        let lockNote = note("settings.split_lock.note")
        gestureLabels.append(lockNote)
        stack.addArrangedSubview(lockNote)
        demo(.lock, title: lock.title, from: lock, in: stack)
        let reassign = SettingsSwitch(title: L10n.text("settings.gesture.reassign"), target: self,
                                      action: #selector(changeReassignment(_:)))
        reassignmentToggle = reassign
        stack.addArrangedSubview(reassign)
        let description = note("settings.gesture.reassign.note")
        reassignmentNote = description
        stack.addArrangedSubview(description)
        demo(.reassign, title: reassign.title, from: reassign, in: stack)
        return stack
    }

    private func makeDetectionSettingsView() -> NSView {
        let stack = makeSettingsStack()
        let detectionNote = NSTextField(
            wrappingLabelWithString: L10n.text("settings.general.drag_detection.note")
        )
        detectionNote.textColor = .secondaryLabelColor
        detectionNote.maximumNumberOfLines = 0
        let detectionNoteContainer = NSStackView(views: [detectionNote])
        detectionNoteContainer.edgeInsets = NSEdgeInsets(top: 6, left: 28, bottom: 6, right: 28)
        stack.addArrangedSubview(detectionNoteContainer)


        sideDwellExpansionCheckbox.target = self
        sideDwellExpansionCheckbox.action = #selector(toggleSideDwellExpansion)
        stack.addArrangedSubview(sideDwellExpansionCheckbox)
        demo(.dwell, title: sideDwellExpansionCheckbox.title, from: sideDwellExpansionCheckbox, in: stack)


        configureSlider(
            sideDwellDurationSlider,
            range: AppSettings.sideDwellDurationRange,
            action: #selector(changeSideDwellDuration(_:))
        )
        addDetectionRow(in: stack,
            title: L10n.text("settings.general.side_dwell.title"),
            detail: L10n.text("settings.general.side_dwell.note"),
            slider: sideDwellDurationSlider,
            valueLabel: sideDwellDurationValue
        )

        configureSlider(
            edgeThresholdSlider,
            range: AppSettings.edgeThresholdRange,
            action: #selector(changeEdgeThreshold(_:))
        )
        addDetectionRow(in: stack,
            title: L10n.text("settings.general.edge_range.title"),
            detail: L10n.text("settings.general.edge_range.note"),
            slider: edgeThresholdSlider,
            valueLabel: edgeThresholdValue
        )

        configureSlider(
            cornerBandSlider,
            range: AppSettings.cornerBandRange,
            action: #selector(changeCornerBand(_:))
        )
        addDetectionRow(in: stack,
            title: L10n.text("settings.general.corner_range.title"),
            detail: L10n.text("settings.general.corner_range.note"),
            slider: cornerBandSlider,
            valueLabel: cornerBandValue
        )

        let resetDetectionButton = NSButton(
            title: L10n.text("settings.general.drag_detection.reset"),
            target: self,
            action: #selector(resetDetectionSettings)
        )
        resetDetectionButton.bezelStyle = .rounded
        stack.addArrangedSubview(resetDetectionButton)

        for row in stack.arrangedSubviews.compactMap({ $0 as? NSStackView }) where !(row is SettingsRow) {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            stack.setCustomSpacing(0, after: row)
        }
        return stack
    }

    private func makeCommandSettingsView() -> NSView {
        let stack = makeSettingsStack()
        let note = NSTextField(
            wrappingLabelWithString: L10n.text("settings.commands.note")
        )
        note.textColor = .secondaryLabelColor
        note.maximumNumberOfLines = 0
        stack.addArrangedSubview(note)

        let grid = NSGridView()
        grid.yPlacement = .center
        grid.rowAlignment = .none
        grid.rowSpacing = 8
        grid.columnSpacing = 10
        for action in ShortcutAction.allCases {
            let label = NSTextField.primaryLabel(action.title)
            if action == .toggleSplitLock { gestureLabels.append(label) }
            let button = NSButton(
                title: L10n.text("common.not_set"),
                target: self,
                action: #selector(recordShortcut(_:))
            )
            button.identifier = NSUserInterfaceItemIdentifier(action.rawValue)
            button.bezelStyle = .rounded
            button.widthAnchor.constraint(equalToConstant: 150).isActive = true
            shortcutButtons[action] = button

            let clearButton = NSButton(
                title: L10n.text("common.clear"),
                target: self,
                action: #selector(clearShortcut(_:))
            )
            clearButton.identifier = NSUserInterfaceItemIdentifier(action.rawValue)
            clearButton.bezelStyle = .rounded
            clearButton.widthAnchor.constraint(equalToConstant: 70).isActive = true
            clearButtons[action] = clearButton

            grid.addRow(with: [label, button, clearButton])
        }
        let titleWidth = ShortcutAction.allCases.map {
            NSTextField.primaryLabel($0.title).fittingSize.width
        }.max() ?? 0
        grid.column(at: 0).width = ceil(titleWidth)
        grid.column(at: 1).width = 150
        grid.column(at: 2).width = 70
        grid.widthAnchor.constraint(equalToConstant: ceil(titleWidth) + 240).isActive = true
        grid.column(at: 0).xPlacement = .leading
        grid.column(at: 1).xPlacement = .leading
        grid.column(at: 2).xPlacement = .leading
        stack.addArrangedSubview(grid)

        stack.addArrangedSubview(NSButton(
            title: L10n.text("settings.commands.clear_all"),
            target: self,
            action: #selector(clearShortcuts)
        ))

        return stack
    }

    private func makeTabRecordSettingsView() -> NSView {
        let stack = makeSettingsStack()
        appManagementHeader.orientation = .vertical
        appManagementHeader.alignment = .leading
        appManagementHeader.spacing = 8
        constraintPromptCheckbox.target = self
        constraintPromptCheckbox.action = #selector(toggleConstraintRecordingPrompts)
        appManagementHeader.addArrangedSubview(constraintPromptCheckbox)
        groupRows(from: constraintPromptCheckbox, in: appManagementHeader)

        let add = NSButton(title: L10n.text("apps.add"), target: self, action: #selector(addManagedApp))
        let measure = NSButton(title: L10n.text("settings.constraints.measure_window"), target: self,
                               action: #selector(acquireConstraintSizes(_:)))
        let remove = NSButton(title: L10n.text("apps.remove"), target: self, action: #selector(toggleAppDeletion))
        let appActionButtons = NSStackView(views: [add, measure, remove])
        appActionButtons.alignment = .centerY
        appManagementHeader.addArrangedSubview(appActionButtons)
        stack.addArrangedSubview(appManagementHeader)
        appManagementHeader.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        constraintRecordsStack.orientation = .vertical
        constraintRecordsStack.alignment = .leading
        constraintRecordsStack.spacing = 0
        stack.addArrangedSubview(constraintRecordsStack)
        constraintRecordsStack.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return stack
    }

    private func makeExperimentalSettingsView() -> NSView {
        let stack = makeSettingsStack()

        missionControlGroupMigrationCheckbox.target = self
        missionControlGroupMigrationCheckbox.action = #selector(
            toggleMissionControlGroupMigration
        )
        stack.addArrangedSubview(missionControlGroupMigrationCheckbox)
        stack.setCustomSpacing(4, after: missionControlGroupMigrationCheckbox)
        let groupMigrationNote = NSTextField(
            wrappingLabelWithString: L10n.text("settings.experimental.group_migration.note")
        )
        groupMigrationLabels = [groupMigrationNote]
        groupMigrationNote.textColor = .secondaryLabelColor
        groupMigrationNote.maximumNumberOfLines = 0
        stack.addArrangedSubview(groupMigrationNote)
        missionControlGroupMigrationRuntimeStatus.font = .systemFont(
            ofSize: 11,
            weight: .medium
        )
        missionControlGroupMigrationRuntimeStatus.maximumNumberOfLines = 0
        stack.addArrangedSubview(missionControlGroupMigrationRuntimeStatus)
        groupRows(from: missionControlGroupMigrationCheckbox, in: stack)

        missionControlLatestPreviewCheckbox.target = self
        missionControlLatestPreviewCheckbox.action = #selector(toggleMissionControlLatestPreview)
        stack.addArrangedSubview(missionControlLatestPreviewCheckbox)
        stack.setCustomSpacing(4, after: missionControlLatestPreviewCheckbox)
        let latestPreviewNote = NSTextField(
            wrappingLabelWithString: L10n.text("settings.experimental.latest_preview.note")
        )
        groupPreviewLabels += [latestPreviewNote]
        latestPreviewNote.textColor = .secondaryLabelColor
        latestPreviewNote.maximumNumberOfLines = 0
        stack.addArrangedSubview(latestPreviewNote)
        groupRows(from: missionControlLatestPreviewCheckbox, in: stack)

        let workspaceEdgeTitle = NSTextField.primaryLabel(L10n.text("settings.experimental.workspace.title")
        )
        workspaceEdgeTitle.font = .systemFont(ofSize: 13, weight: .medium)
        stack.addArrangedSubview(workspaceEdgeTitle)
        let workspaceEdgeNote = NSTextField(
            wrappingLabelWithString: L10n.text("settings.experimental.workspace.note")
        )
        workspaceEdgeNote.textColor = .secondaryLabelColor
        workspaceEdgeNote.maximumNumberOfLines = 0
        stack.addArrangedSubview(workspaceEdgeNote)
        workspaceEdgeDelayStatus.textColor = .secondaryLabelColor
        stack.addArrangedSubview(workspaceEdgeDelayStatus)
        let workspaceEdgeButtons = NSStackView(
            views: [delayWorkspaceEdgeButton, resetWorkspaceEdgeButton]
        )
        workspaceEdgeButtons.orientation = .horizontal
        workspaceEdgeButtons.spacing = 10
        stack.addArrangedSubview(workspaceEdgeButtons)
        groupRows(from: workspaceEdgeTitle, in: stack)


        let previewMemoryTitle = NSTextField.primaryLabel(L10n.text("settings.experimental.preview.title")
        )
        previewMemoryTitle.font = .systemFont(ofSize: 13, weight: .medium)
        stack.addArrangedSubview(previewMemoryTitle)
        let previewMemoryNote = NSTextField(
            wrappingLabelWithString: L10n.text("settings.experimental.preview.note")
        )
        groupPreviewLabels += [previewMemoryTitle, previewMemoryNote]
        previewMemoryNote.textColor = .secondaryLabelColor
        previewMemoryNote.maximumNumberOfLines = 0
        stack.addArrangedSubview(previewMemoryNote)

        previewMemoryLimitSlider.minValue = Double(
            AppSettings.missionControlPreviewMemoryLimitRange.lowerBound
        )
        previewMemoryLimitSlider.maxValue = Double(
            AppSettings.missionControlPreviewMemoryLimitRange.upperBound
        )
        previewMemoryLimitSlider.numberOfTickMarks = 8
        previewMemoryLimitSlider.allowsTickMarkValuesOnly = true
        previewMemoryLimitSlider.isContinuous = false
        previewMemoryLimitSlider.widthAnchor.constraint(
            equalToConstant: 300
        ).isActive = true
        previewMemoryLimitSlider.target = self
        previewMemoryLimitSlider.action = #selector(
            changeMissionControlPreviewMemoryLimit
        )
        previewMemoryLimitValue.alignment = .right
        previewMemoryLimitValue.font = .monospacedDigitSystemFont(
            ofSize: 12,
            weight: .regular
        )
        previewMemoryLimitValue.widthAnchor.constraint(
            equalToConstant: 70
        ).isActive = true
        let previewMemoryRow = NSStackView(
            views: [previewMemoryLimitSlider, previewMemoryLimitValue]
        )
        previewMemoryRow.orientation = .horizontal
        previewMemoryRow.alignment = .centerY
        previewMemoryRow.spacing = 12
        stack.addArrangedSubview(previewMemoryRow)
        stack.addArrangedSubview(clearPreviewCacheButton)
        groupRows(from: previewMemoryTitle, in: stack)
        for detail in [groupMigrationNote, latestPreviewNote, workspaceEdgeNote, previewMemoryNote] {
            detail.font = .systemFont(ofSize: 12)
        }
        for row in stack.arrangedSubviews.compactMap({ $0 as? SettingsRow }) {
            row.spacing = 5
            row.edgeInsets.top = 10
            row.edgeInsets.bottom = 10
        }

        return stack
    }

    private let groups: [(String, [SettingsCategory])] = [
        ("settings.group.application", [.general]),
        ("settings.group.layout", [.resize, .movement, .ratios, .tabRecords]),
        ("settings.group.input", [.gesture, .detection, .commands]),
        ("settings.group.help", [.guide, .experimental])
    ]

    private var rows: [(String, SettingsCategory?)] {
        groups.flatMap { key, categories in
            [(L10n.text(key), nil)] + categories.map { ($0.title, Optional($0)) }
        }
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { rows[row].1 == nil }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { rows[row].1 != nil }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { rows[row].1 == nil ? (row == 0 ? 26 : 20) : 32 }

    private struct PreviewItem {
        let anchor: SettingsRow
        let scene: DemoScene
        let title: String
    }

    private let previewPanel = NSView()
    private var previewHeight: NSLayoutConstraint!
    private var previewItems: [PreviewItem] = []
    private var previewActive = false
    private weak var previewHost: NSHostingView<OperationPreview>?
    private var currentPreview: Int?

    private func demo(_ scene: DemoScene, title: String, from first: NSView, in stack: NSStackView) {
        let index = previewItems.count
        let row = groupRows(from: first, in: stack)
        previewItems.append(PreviewItem(anchor: row, scene: scene, title: title))
        row.onEnter = { [weak self] in
            guard let self, self.linkedPointer != NSEvent.mouseLocation else { return }
            self.linkedPointer = nil
            self.displayPreview(index)
        }
    }

    @discardableResult
    private func groupRows(from first: NSView, in stack: NSStackView) -> SettingsRow {
        let row = SettingsRow()
        let views = stack.arrangedSubviews.drop(while: { $0 !== first })
        for view in Array(views) {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
            row.addArrangedSubview(view)
            if view is SettingsSwitch || view is NSTextField {
                view.widthAnchor.constraint(equalTo: row.widthAnchor, constant: -(row.edgeInsets.left + row.edgeInsets.right)).isActive = true
            }
        }
        stack.addArrangedSubview(row)
        stack.setCustomSpacing(0, after: row)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor,
            constant: -(stack.edgeInsets.left + stack.edgeInsets.right)).isActive = true
        return row
    }

    private func styleSettingGroups(_ view: NSView) {
        guard let stack = view as? NSStackView, stack.orientation == .vertical else { return }
        let children = stack.arrangedSubviews
        for (index, child) in children.enumerated() {
            guard let row = child as? SettingsRow else {
                styleSettingGroups(child)
                continue
            }
            let first = index == 0 || !(children[index - 1] is SettingsRow)
            let last = index + 1 == children.count || !(children[index + 1] is SettingsRow)
            row.configureEdges(first: first, last: last)
            if stack is GuideSectionStack {
                row.layer?.cornerRadius = 0
            } else {
                stack.setCustomSpacing(last ? 9 : 0, after: row)
            }
        }
    }

    private func displayPreview(_ index: Int?) {
        guard index != currentPreview else { return }
        if let previous = currentPreview { previewItems[previous].anchor.showsPreview = false }
        currentPreview = index
        if let index { previewItems[index].anchor.showsPreview = true }
        updatePreviewPanel()
    }

    private func setPreviewActive(_ active: Bool) {
        guard previewActive != active else { return }
        previewActive = active
        if let previewHost {
            // Keep the caption and SwiftUI state when focus moves elsewhere.
            previewHost.rootView.playback.setRunning(active, at: Date())
        } else if active {
            updatePreviewPanel()
        }
    }

    private func updatePreviewPanel() {
        let index = currentPreview
        previewPanel.subviews.forEach { $0.removeFromSuperview() }
        let inGuide = selectedCategory == .guide && index != nil
        guideBar.isHidden = !inGuide
        previewHeight.constant = index == nil ? 0 : (inGuide ? 213 : 180)
        previewHost = nil
        guard let index else { return }
        let item = previewItems[index]
        let caption = NSTextField(labelWithString: item.title)
        caption.font = .systemFont(ofSize: 12, weight: .medium)
        caption.textColor = .secondaryLabelColor
        var playback = DemoClock()
        playback.setRunning(previewActive, at: Date())
        let host = NSHostingView(rootView: OperationPreview(scene: item.scene, title: item.title, playback: playback))
        previewHost = host
        for child in [caption, host] {
            child.translatesAutoresizingMaskIntoConstraints = false
            previewPanel.addSubview(child)
        }
        NSLayoutConstraint.activate([
            caption.topAnchor.constraint(equalTo: host.bottomAnchor, constant: 5),
            caption.centerXAnchor.constraint(equalTo: previewPanel.centerXAnchor),
            host.centerXAnchor.constraint(equalTo: previewPanel.centerXAnchor),
            host.topAnchor.constraint(equalTo: previewPanel.topAnchor, constant: 10)
        ])
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        rows[row].1 == nil ? nil : SettingsSidebarCategoryRow()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let category = rows[row].1 else {
            let label = NSTextField(labelWithString: rows[row].0)
            label.font = .systemFont(ofSize: 11, weight: .semibold)
            label.textColor = .secondaryLabelColor
            let header = NSTableCellView()
            label.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 15),
                label.centerYAnchor.constraint(equalTo: header.centerYAnchor)
            ])
            return header
        }
        let cell = SettingsSidebarCell()
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: category.symbol, accessibilityDescription: nil)
        icon.contentTintColor = .controlAccentColor
        let label = NSTextField.primaryLabel(category.title)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        cell.toolTip = category.title
        for view in [icon, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(view)
        }
        cell.textField = label
        cell.imageView = icon
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 5),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 20),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 9),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4)
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !navigating, rows.indices.contains(navigation.selectedRow), let category = rows[navigation.selectedRow].1 else { return }
        finishRecording()
        showSettingsCategory(category, resetScroll: true)
    }

    private func showSettingsCategory(
        _ category: SettingsCategory,
        resetScroll: Bool
    ) {
        let view: NSView
        if category == .guide {
            guard GuideSection.allCases.indices.contains(guideBar.selectedSegment),
                  let group = guideGroups[GuideSection.allCases[guideBar.selectedSegment]] else { return }
            view = group
        } else {
            guard let page = categoryViews[category] else { return }
            view = page
        }
        navigationRing?.removeFromSuperlayer()
        linkedPointer = nil
        scrollGeneration += 1
        if selectedCategory == .tabRecords, category != .tabRecords {
            selectingApps = false
            selectedApps.removeAll()
        }
        selectedCategory = category
        if category == .general { updateCaptureControls(allowed: capturePreflight()) }
        guideReturn.isHidden = true
        heading.stringValue = category.title
        if category == .tabRecords { refreshConstraintRecords() }
        displayPreview(previewItems.firstIndex { $0.anchor.isDescendant(of: view) })

        NSLayoutConstraint.deactivate(categoryContentConstraints)
        categoryContentConstraints.removeAll()
        for subview in settingsDocumentView.subviews {
            subview.removeFromSuperview()
        }

        view.translatesAutoresizingMaskIntoConstraints = false
        settingsDocumentView.addSubview(view)
        let inset: CGFloat = 20
        categoryContentConstraints = [
            view.leadingAnchor.constraint(equalTo: settingsDocumentView.leadingAnchor, constant: inset),
            view.trailingAnchor.constraint(equalTo: settingsDocumentView.trailingAnchor, constant: -inset),
            view.topAnchor.constraint(equalTo: settingsDocumentView.topAnchor, constant: 8),
            view.bottomAnchor.constraint(
                lessThanOrEqualTo: settingsDocumentView.bottomAnchor, constant: -16
            )
        ]
        NSLayoutConstraint.activate(categoryContentConstraints)
        settingsDocumentView.layoutSubtreeIfNeeded()
        if resetScroll {
            positionScrollViewAtTop()
        }
    }

    private func configureSlider(_ slider: NSSlider, range: ClosedRange<Double>, action: Selector) {
        slider.minValue = range.lowerBound
        slider.maxValue = range.upperBound
        slider.numberOfTickMarks = 0
        slider.isContinuous = false
        slider.target = self
        slider.action = action
        slider.widthAnchor.constraint(equalToConstant: 300).isActive = true
    }

    private func addDetectionRow(in stack: NSStackView,
        title: String,
        detail: String,
        slider: NSSlider,
        valueLabel: NSTextField
    ) {
        let titleField = NSTextField.primaryLabel(title)
        titleField.font = .systemFont(ofSize: 13, weight: .medium)

        let detailField = NSTextField(wrappingLabelWithString: detail)
        detailField.textColor = .secondaryLabelColor
        detailField.font = .systemFont(ofSize: 11)
        detailField.maximumNumberOfLines = 0
        if slider === sideDwellDurationSlider { dwellLabels = [titleField, detailField] }

        valueLabel.alignment = .right
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        valueLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 54).isActive = true

        let sliderRow = NSStackView(views: [slider, valueLabel])
        sliderRow.orientation = .horizontal
        sliderRow.alignment = .centerY
        sliderRow.spacing = 12

        for item in [titleField, detailField, sliderRow] as [NSView] { stack.addArrangedSubview(item) }
        let scene: DemoScene = slider === cornerBandSlider ? .corner : slider === edgeThresholdSlider ? .edge : .dwell
        demo(scene, title: title, from: titleField, in: stack)
    }

    private func addResizeMenu(_ menu: NSPopUpButton, title: String, detail: NSTextField,
                               action: Selector, preview: String) {
        let label = NSTextField.primaryLabel(title)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        let line = NSStackView()
        line.addView(label, in: .leading)
        line.addView(menu, in: .trailing)
        menu.setAccessibilityLabel(title)
        menu.target = self
        menu.action = action
        detail.textColor = .secondaryLabelColor
        linkedResizeOptionsStack.addArrangedSubview(line)
        linkedResizeOptionsStack.addArrangedSubview(detail)
        demo(.resize(preview), title: title, from: line, in: linkedResizeOptionsStack)
        if let row = line.superview as? SettingsRow {
            line.widthAnchor.constraint(equalTo: row.widthAnchor, constant: -56).isActive = true
        }
    }


    private func refresh() {
        refreshGestureOptions()
        if let index = AppLanguage.allCases.firstIndex(of: pendingLanguage) {
            languagePopup.selectItem(at: index)
        }
        applyLanguageButton.title = L10n.text(
            "settings.language.apply_restart",
            language: pendingLanguage
        )
        applyLanguageButton.isEnabled = pendingLanguage != L10n.language
        launchCheckbox.state = settings.launchAtLogin ? .on : .off
        restoreSizeOnMoveCheckbox.state = settings.restoreSnappedWindowSizeOnMove ? .on : .off
        linkedResizeCheckbox.state = settings.linkedResizeEnabled ? .on : .off
        raiseConnectedWindowsOnClickCheckbox.state = settings.raiseConnectedWindowsOnClick
            ? .on
            : .off
        raiseConnectedWindowsOnClickCheckbox.isEnabled = settings.linkedResizeEnabled
        for (menu, value, detail) in [
            (modePopup, settings.linkedResizeDisplayMode.rawValue, modeDetail),
            (stylePopup, settings.linkedResizePresentationStyle.rawValue, styleDetail)
        ] {
            menu.selectItem(at: menu.indexOfItem(withRepresentedObject: value))
            menu.isEnabled = settings.linkedResizeEnabled
            detail.stringValue = menu.selectedItem?.toolTip ?? ""
        }
        resizeCursorAdornmentCheckbox.state = settings
            .resizeCursorAdornmentEnabled ? .on : .off
        resizeCursorAdornmentCheckbox.isEnabled = settings
            .linkedResizeEnabled
        resizeCursorAdornmentDistanceSlider.doubleValue = settings
            .resizeCursorAdornmentDistance
        resizeCursorAdornmentDistanceSlider.isEnabled = settings.linkedResizeEnabled
            && settings.resizeCursorAdornmentEnabled
        resizeCursorAdornmentDistanceValue.stringValue = String(
            format: "%d pt",
            Int(settings.resizeCursorAdornmentDistance.rounded())
        )
        resizeCursorAdornmentDistanceValue.textColor = resizeCursorAdornmentDistanceSlider
            .isEnabled ? InterfacePalette.primaryText : .tertiaryLabelColor
        linkedResizeOptionsStack.alphaValue = settings.linkedResizeEnabled
            ? 1
            : 0.45
        sideDwellExpansionCheckbox.state = settings.sideDwellExpansionEnabled ? .on : .off
        sideDwellDurationSlider.isEnabled = settings.sideDwellExpansionEnabled
        sideDwellDurationValue.textColor = settings.sideDwellExpansionEnabled ? InterfacePalette.primaryText : .tertiaryLabelColor
        sideDwellDurationSlider.doubleValue = settings.sideDwellDuration
        sideDwellDurationValue.stringValue = L10n.format(
            "value.seconds",
            settings.sideDwellDuration
        )
        missionControlLatestPreviewCheckbox.state = settings
            .missionControlLatestPreviewEnabled ? .on : .off
        assistLayoutSwitchingCheckbox.state = settings
            .assistLayoutSwitchingEnabled ? .on : .off
        missionControlGroupMigrationCheckbox.state = settings
            .missionControlGroupMigrationEnabled ? .on : .off
        if let status = onMissionControlGroupMigrationRuntimeStatusRequest?() {
            missionControlGroupMigrationRuntimeStatus.stringValue = status
                .isAvailable
                ? L10n.text("settings.experimental.api_status.available")
                : L10n.text("settings.experimental.api_status.unavailable")
            missionControlGroupMigrationRuntimeStatus.textColor = status
                .isAvailable ? .secondaryLabelColor : .systemRed
            missionControlGroupMigrationRuntimeStatus.toolTip = status.detail
        } else {
            missionControlGroupMigrationRuntimeStatus.stringValue =
                L10n.text("settings.experimental.api_status.pending")
            missionControlGroupMigrationRuntimeStatus.textColor =
                .secondaryLabelColor
            missionControlGroupMigrationRuntimeStatus.toolTip = nil
        }
        edgeThresholdSlider.doubleValue = settings.edgeThreshold
        edgeThresholdValue.stringValue = "\(Int(settings.edgeThreshold.rounded())) pt"
        cornerBandSlider.doubleValue = settings.cornerBand
        cornerBandValue.stringValue = "\(Int(settings.cornerBand.rounded())) pt"
        constraintPromptCheckbox.state = settings.constraintRecordingPromptsEnabled
            ? .on
            : .off
        previewMemoryLimitSlider.doubleValue = Double(
            settings.missionControlPreviewMemoryLimitMiB
        )
        previewMemoryLimitValue.stringValue = String(
            format: "%d MiB",
            AppSettings.missionControlPreviewTotalMemoryLimitMiB(
                settings.missionControlPreviewMemoryLimitMiB
            )
        )
        for label in groupPreviewLabels { label.alphaValue = settings.groupPreviewAvailable ? 1 : 0.45 }
        for label in groupMigrationLabels { label.alphaValue = settings.linkedResizeEnabled ? 1 : 0.45 }
        for label in dwellLabels { label.alphaValue = settings.sideDwellExpansionEnabled ? 1 : 0.45 }
        cursorDistanceTitle?.alphaValue = settings.resizeCursorAdornmentEnabled || !settings.linkedResizeEnabled ? 1 : 0.45
        missionControlLatestPreviewCheckbox.isEnabled = settings.groupPreviewAvailable
        missionControlGroupMigrationCheckbox.isEnabled = settings.linkedResizeEnabled
        previewMemoryLimitSlider.isEnabled = settings.groupPreviewAvailable
        clearPreviewCacheButton.isEnabled = settings.windowPreviewsEnabled
        previewMemoryLimitValue.textColor = settings.groupPreviewAvailable
            ? InterfacePalette.primaryText
            : .tertiaryLabelColor
        refreshConstraintRecords()

        let values = settings.shortcuts
        for action in ShortcutAction.allCases {
            let binding = values[action]
            shortcutButtons[action]?.title = binding?.displayText
                ?? L10n.text("common.not_set")
            clearButtons[action]?.isEnabled = binding != nil
        }
    }

    private func refreshConstraintRecords() {
        for view in constraintRecordsStack.arrangedSubviews {
            constraintRecordsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        constraintIdentitiesByControlID.removeAll()
        updateAppRows.removeAll()

        let records = constraintRegistry.records
        if selectedCategory == .tabRecords {
            heading.stringValue = selectingApps ? L10n.text("apps.remove_registration") : selectedCategory.title
        }
        appManagementHeader.isHidden = selectingApps
        if selectingApps {
            showAppDeletionChoices(records)
            return
        }
        guard !records.isEmpty else {
            let empty = NSTextField(
                wrappingLabelWithString: L10n.text("settings.constraints.empty")
            )
            empty.textColor = .secondaryLabelColor
            constraintRecordsStack.addArrangedSubview(empty)
            return
        }

        for (index, record) in records.enumerated() {
            let controlID = "constraint-record-\(index)"
            constraintIdentitiesByControlID[controlID] = record.identity

            var appName = record.displayName

            if record.candidateConflict || record.needsVerification {
                appName += L10n.text("settings.constraints.needs_review_suffix")
            }

            let inclusion = SettingsSwitch(title: L10n.text("apps.include"),
                target: self, action: #selector(changeSnapInclusion(_:)))
            inclusion.control.identifier = NSUserInterfaceItemIdentifier(controlID)
            inclusion.state = record.snapExcluded == true ? .off : .on

            let verifyButton = NSButton(
                title: L10n.text("settings.constraints.measure"),
                target: self,
                action: #selector(acquireConstraintSizes(_:))
            )
            verifyButton.identifier = NSUserInterfaceItemIdentifier(controlID)
            verifyButton.isEnabled = !constraintMeasurementInProgress

            let inspectButton = NSButton(
                title: L10n.text("settings.constraints.inspect"),
                target: self,
                action: #selector(inspectConstraintRecord(_:))
            )
            inspectButton.identifier = NSUserInterfaceItemIdentifier(controlID)

            let deleteButton = NSButton(
                title: L10n.text("common.delete"),
                target: self,
                action: #selector(deleteConstraintRecord(_:))
            )
            deleteButton.identifier = NSUserInterfaceItemIdentifier(controlID)

            let buttons = NSStackView(
                views: [NSTextField.primaryLabel(L10n.text("apps.sizes")), verifyButton, inspectButton, deleteButton]
            )
            buttons.orientation = .horizontal
            buttons.alignment = .centerY
            buttons.spacing = 8

            let id = record.identity
            let disclosure = AppDisclosure(name: appName, expanded: expandedApps.contains(id))
            let detail = makeSettingsStack()
            detail.spacing = 9
            detail.edgeInsets = NSEdgeInsets(top: 2, left: SettingsRow.textInset, bottom: 8, right: 0)
            detail.addArrangedSubview(inclusion)
            inclusion.widthAnchor.constraint(equalTo: detail.widthAnchor, constant: -detail.edgeInsets.left).isActive = true
            let options = makeSettingsStack()
            options.spacing = 6
            options.edgeInsets = NSEdgeInsets(top: 0, left: 18, bottom: 4, right: 0)
            let boxes = SnapRestriction.allCases.enumerated().map { index, route in
                let box = NSButton(checkboxWithTitle: L10n.text("apps.disable." + route.rawValue),
                                   target: self, action: #selector(changeInputRestriction(_:)))
                box.identifier = NSUserInterfaceItemIdentifier(controlID)
                box.tag = index
                box.state = record.disabledInputs?.contains(route) == true ? .on : .off
                options.addArrangedSubview(box)
                return box
            }
            detail.addArrangedSubview(options)
            detail.addArrangedSubview(buttons)
            let row = SettingsRow()
            // The disclosure uses the leading margin for its chevron and hit target.
            row.edgeInsets.left = 0
            row.addArrangedSubview(disclosure)
            disclosure.widthAnchor.constraint(equalTo: row.widthAnchor, constant: -row.edgeInsets.right).isActive = true
            constraintRecordsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: constraintRecordsStack.widthAnchor).isActive = true
            disclosure.changed = { [weak self, weak row, weak disclosure] expanded in
                guard let self, let row, let disclosure else { return }
                if expanded {
                    self.expandedApps.insert(id)
                    row.addArrangedSubview(detail)
                    detail.widthAnchor.constraint(equalTo: disclosure.widthAnchor).isActive = true
                } else {
                    self.expandedApps.remove(id)
                    row.removeArrangedSubview(detail)
                    detail.removeFromSuperview()
                }
            }
            if disclosure.expanded { disclosure.changed?(true) }
            let sizeLabel = buttons.arrangedSubviews.first as? NSTextField
            updateAppRows[id] = { [weak self, weak disclosure] value in
                let included = value.snapExcluded != true
                disclosure?.update(value)
                boxes.forEach { $0.isEnabled = included }
                verifyButton.isEnabled = included && self?.constraintMeasurementInProgress == false
                deleteButton.isEnabled = included
                sizeLabel?.textColor = included ? InterfacePalette.primaryText : .disabledControlTextColor
                // Inspection is read-only, including while excluded.
            }
            updateAppRows[id]?(record)
        }
        styleSettingGroups(constraintRecordsStack)
    }

    private func constraintDisplayValue(_ value: CGFloat?) -> String {
        guard let value else { return L10n.text("settings.constraints.not_measured") }
        return String(format: "%.0f pt", value)
    }

    @objc private func changeLanguageSelection() {
        guard let rawValue = languagePopup.selectedItem?.representedObject as? String,
              let language = AppLanguage(rawValue: rawValue) else {
            pendingLanguage = L10n.language
            refresh()
            return
        }
        pendingLanguage = language
        applyLanguageButton.title = L10n.text(
            "settings.language.apply_restart",
            language: language
        )
        applyLanguageButton.isEnabled = language != L10n.language
    }

    @objc private func applyLanguage() {
        guard pendingLanguage != L10n.language else { return }
        guard !constraintMeasurementInProgress else {
            let alert = NSAlert()
            alert.messageText = L10n.text("settings.language.busy.title")
            alert.informativeText = L10n.text("settings.language.busy.detail")
            alert.runModal()
            return
        }
        guard onLanguageApply?(pendingLanguage) == true else {
            let alert = NSAlert()
            alert.messageText = L10n.text("settings.language.relaunch_failed.title")
            alert.informativeText = L10n.text("settings.language.relaunch_failed.detail")
            alert.runModal()
            return
        }
        applyLanguageButton.isEnabled = false
    }

    @objc private func toggleConstraintRecordingPrompts() {
        settings.constraintRecordingPromptsEnabled = constraintPromptCheckbox.state == .on
    }

    private func editAppManagement(refreshRecords: Bool = true, _ edit: () throws -> Void) {
        guard !constraintMeasurementOperationActive, canEditAppManagement?() != false else {
            let alert = NSAlert()
            alert.messageText = L10n.text("constraints.alert.busy.title")
            alert.runModal()
            refreshConstraintRecords()
            return
        }
        do {
            try edit()
            if refreshRecords { refreshConstraintRecords() }
        } catch {
            NSAlert(error: error).runModal()
            refreshConstraintRecords()
        }
    }

    @objc private func changeSnapInclusion(_ sender: NSSwitch) {
        guard let identity = constraintIdentity(for: sender) else { return }
        // Keep the live NSSwitch in the row until its native animation finishes.
        editAppManagement(refreshRecords: false) {
            try constraintRegistry.setExcluded(sender.state == .off, for: identity)
            if let record = constraintRegistry.record(for: identity) { updateAppRows[identity]?(record) }
            onAppExclusionsChanged?()
        }
    }

    @objc private func changeInputRestriction(_ sender: NSButton) {
        guard let id = constraintIdentity(for: sender), SnapRestriction.allCases.indices.contains(sender.tag) else { return }
        editAppManagement(refreshRecords: false) {
            try constraintRegistry.setDisabled(sender.state == .on, input: SnapRestriction.allCases[sender.tag], for: id)
            if let record = constraintRegistry.record(for: id) { updateAppRows[id]?(record) }
            onInputRestrictionsChanged?()
        }
    }

    @objc private func addManagedApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let app = constraintIdentityResolver.resolve(bundleURL: url) else {
            let alert = NSAlert()
            alert.messageText = L10n.text("apps.unavailable")
            alert.runModal()
            return
        }
        editAppManagement {
            try constraintRegistry.registerApp(identity: app.identity, displayName: app.displayName)
            expandedApps.insert(app.identity)
        }
    }

    @objc private func toggleAppDeletion() {
        selectingApps.toggle()
        selectedApps.removeAll()
        refreshConstraintRecords()
    }

    private func showAppDeletionChoices(_ records: [AppConstraintRecord]) {
        let instructions = note("apps.choose_removal")
        constraintRecordsStack.addArrangedSubview(instructions)
        instructions.widthAnchor.constraint(equalTo: constraintRecordsStack.widthAnchor).isActive = true
        constraintRecordsStack.setCustomSpacing(12, after: instructions)
        selectedApps.formIntersection(records.map(\.identity))
        for (index, record) in records.enumerated() {
            let id = "app-choice-\(index)"
            let button = NSButton(checkboxWithTitle: record.displayName, target: self,
                                  action: #selector(selectAppForDeletion(_:)))
            constraintIdentitiesByControlID[id] = record.identity
            button.identifier = NSUserInterfaceItemIdentifier(id)
            button.state = selectedApps.contains(record.identity) ? .on : .off
            button.lineBreakMode = .byTruncatingTail
            button.toolTip = record.displayName
            constraintRecordsStack.addArrangedSubview(button)
            let row = groupRows(from: button, in: constraintRecordsStack)
            button.alignment = .left
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true
            button.widthAnchor.constraint(equalTo: row.widthAnchor,
                                          constant: -(row.edgeInsets.left + row.edgeInsets.right)).isActive = true
        }
        confirmAppDeletion.target = self
        confirmAppDeletion.action = #selector(deleteSelectedApps)
        confirmAppDeletion.bezelStyle = .rounded
        confirmAppDeletion.hasDestructiveAction = true
        updateAppDeletionCount()
        let cancel = NSButton(title: L10n.text("common.cancel"), target: self, action: #selector(toggleAppDeletion))
        let actions = NSStackView()
        actions.alignment = .centerY
        actions.spacing = 8
        actions.addView(cancel, in: .trailing)
        actions.addView(confirmAppDeletion, in: .trailing)
        constraintRecordsStack.addArrangedSubview(actions)
        actions.widthAnchor.constraint(equalTo: constraintRecordsStack.widthAnchor).isActive = true
        styleSettingGroups(constraintRecordsStack)
    }

    @objc private func selectAppForDeletion(_ sender: NSButton) {
        guard let identity = constraintIdentity(for: sender) else { return }
        if sender.state == .on { selectedApps.insert(identity) } else { selectedApps.remove(identity) }
        updateAppDeletionCount()
    }

    private func updateAppDeletionCount() {
        confirmAppDeletion.title = selectedApps.isEmpty
            ? L10n.text("apps.remove_registration")
            : L10n.format("apps.delete_count", selectedApps.count)
        confirmAppDeletion.isEnabled = !selectedApps.isEmpty
    }

    @objc private func deleteSelectedApps() {
        guard selectingApps, !selectedApps.isEmpty else { return }
        editAppManagement {
            let exclusionChanged = selectedApps.contains { constraintRegistry.record(for: $0)?.snapExcluded == true }
            try constraintRegistry.deleteApps(selectedApps)
            expandedApps.subtract(selectedApps)
            selectedApps.removeAll()
            selectingApps = false
            if exclusionChanged { onAppExclusionsChanged?() } else { onInputRestrictionsChanged?() }
        }
    }

    private func selectMeasurementItem(titles: [String], title: String, detail: String? = nil) -> Int? {
        guard titles.count > 1 else { return titles.isEmpty ? nil : 0 }
        let selector = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 360, height: 26), pullsDown: false)
        // NSPopUpButton coalesces identical titles. Keep one entry per identity.
        for name in titles {
            let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            selector.menu?.addItem(item)
        }
        selector.selectItem(at: 0)
        let alert = NSAlert()
        alert.messageText = title
        if let detail { alert.informativeText = detail }
        alert.accessoryView = selector
        alert.addButton(withTitle: L10n.text("common.select"))
        alert.addButton(withTitle: L10n.text("common.cancel"))
        guard alert.runModal() == .alertFirstButtonReturn, titles.indices.contains(selector.indexOfSelectedItem) else { return nil }
        return selector.indexOfSelectedItem
    }

    @objc private func acquireConstraintSizes(_ sender: NSButton) {
        guard !constraintMeasurementInProgress else { return }
        let requestedIdentity = constraintIdentity(for: sender)
        var apps: [String: (identity: AppConstraintIdentity, displayName: String)] = [:]
        let windows = constraintWindowService.windowsForExplicitMeasurement().filter { window in
            guard let app = constraintIdentityResolver.resolve(window),
                  requestedIdentity == nil || requestedIdentity == app.identity else { return false }
            apps[window.stableIdentity] = app
            return true
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        guard !windows.isEmpty else {
            let alert = NSAlert()
            alert.messageText = L10n.text("constraints.alert.window_unavailable.title")
            if let requestedIdentity, let record = constraintRegistry.record(for: requestedIdentity) {
                alert.informativeText = L10n.format("constraints.alert.open_window.detail", record.displayName)
            }
            alert.runModal()
            return
        }

        let appNames = Dictionary(apps.values.map { ($0.identity, $0.displayName) },
                                  uniquingKeysWith: { first, _ in first })
        let identities = appNames.keys.sorted {
            let order = appNames[$0, default: ""].localizedStandardCompare(appNames[$1, default: ""])
            return order == .orderedSame ? $0.storageKey < $1.storageKey : order == .orderedAscending
        }
        let names = identities.map { id -> String in
            let name = appNames[id, default: id.bundleIdentifier]
            return appNames.values.filter { $0 == name }.count > 1 ? "\(name) (\(id.webAppID ?? id.bundleIdentifier))" : name
        }
        guard let appIndex = selectMeasurementItem(titles: names, title: L10n.text("settings.constraints.measure_window")) else { return }
        let selected = identities[appIndex]
        let appWindows = windows.filter { apps[$0.stableIdentity]?.identity == selected }
        var duplicateCounts: [String: Int] = [:]
        let titles = appWindows.enumerated().map { index, item in
            let name = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = name.isEmpty ? L10n.format("common.window_number", index + 1) : name
            duplicateCounts[title, default: 0] += 1
            let count = duplicateCounts[title, default: 1]
            return count == 1 ? title : "\(title) (\(count))"
        }
        guard let index = selectMeasurementItem(titles: titles,
                    title: L10n.text("constraints.alert.select_window.title"),
                    detail: L10n.text("constraints.alert.select_window.detail")) else { return }
        let window = appWindows[index]
        guard let app = apps[window.stableIdentity] else { return }
        guard let screen = bestScreen(for: window.frame) else {
            let alert = NSAlert()
            alert.messageText = L10n.text("constraints.alert.window_unavailable.title")
            alert.informativeText =
                L10n.text("constraints.alert.display_unavailable.detail")
            alert.runModal()
            return
        }

        let alert = NSAlert()
        alert.messageText = L10n.text("settings.constraints.measure")
        alert.informativeText = L10n.text("constraints.alert.measure.detail")
        alert.addButton(withTitle: L10n.text("common.measure"))
        alert.addButton(withTitle: L10n.text("common.cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        guard onConstraintMeasurementWillBegin?(window.stableIdentity) ?? true else {
            let busy = NSAlert()
            busy.messageText = L10n.text("constraints.alert.busy.title")
            busy.informativeText =
                L10n.text("constraints.alert.busy.detail")
            busy.runModal()
            return
        }

        constraintMeasurementInProgress = true
        constraintMeasurementOperationActive = true
        constraintMeasurementProgressPanel.begin(
            displayName: app.displayName,
            screen: screen
        ) { [weak self] in
            guard let self else { return }
            self.constraintMeasurementInProgress = false
            self.refreshConstraintRecords()
        }
        refreshConstraintRecords()
        constraintMeasurementEngine.measure(
            window: window,
            screenFrame: screen.visibleFrame,
            backingScaleFactor: screen.backingScaleFactor,
            progress: { [weak self] progress in
                self?.constraintMeasurementProgressPanel.update(progress)
            }
        ) { [weak self] result in
            guard let self else { return }
            self.constraintMeasurementOperationActive = false
            if !result.confirmedValues.isEmpty {
                self.constraintRegistry.applyExplicitMeasurement(
                    result.confirmedValues, identity: app.identity, displayName: app.displayName
                )
            }
            self.onConstraintMeasurementDidEnd?()
            self.refreshConstraintRecords()
            self.constraintMeasurementProgressPanel.finish(
                confirmedValueCount: result.confirmedValues.count,
                restoredOriginalFrame: result.restoredOriginalFrame
            )
        }
    }

    @objc private func inspectConstraintRecord(_ sender: NSButton) {
        guard let identity = constraintIdentity(for: sender),
              let record = constraintRegistry.record(for: identity)
        else { return }

        let labels = [
            L10n.text("constraint.bound.min_width"),
            L10n.text("constraint.bound.min_height"),
            L10n.text("constraint.bound.max_width"),
            L10n.text("constraint.bound.max_height")
        ].map {
            NSTextField.primaryLabel($0)
        }
        let values = AppConstraintBound.allCases.map { bound -> NSTextField in
            let value = NSTextField.primaryLabel(constraintDisplayValue(
                    record.knownValue(for: bound)
                )
            )
            value.alignment = .right
            value.font = .monospacedDigitSystemFont(
                ofSize: 12,
                weight: .regular
            )
            value.widthAnchor.constraint(equalToConstant: 110).isActive = true
            return value
        }
        let grid = NSGridView()
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.rowSpacing = 6
        grid.columnSpacing = 10
        for index in values.indices {
            let bound = AppConstraintBound.allCases[index]
            let review = record.candidateConflictBounds.contains(bound) || record.verificationRequiredBounds.contains(bound)
            let status = NSTextField.primaryLabel(review ? L10n.text("apps.review") : "")
            grid.addRow(with: [labels[index], values[index], status])
        }

        // NSAlert does not derive an accessory view's outer size from the
        // accessory's Auto Layout content. Give it a concrete container so
        // the value grid cannot collapse to a zero-sized mystery panel.
        let valuePanel = NSView(
            frame: NSRect(x: 0, y: 0, width: max(320, grid.fittingSize.width), height: 112)
        )
        valuePanel.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: valuePanel.leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: valuePanel.trailingAnchor),
            grid.topAnchor.constraint(equalTo: valuePanel.topAnchor, constant: 4),
            grid.bottomAnchor.constraint(equalTo: valuePanel.bottomAnchor, constant: -4)
        ])

        let alert = NSAlert()
        alert.messageText = L10n.format(
            "constraints.alert.values.title",
            record.displayName
        )
        alert.informativeText = L10n.text("constraints.alert.values.detail")
        alert.accessoryView = valuePanel
        alert.addButton(withTitle: L10n.text("common.close"))
        alert.runModal()
    }

    @objc private func deleteConstraintRecord(_ sender: NSButton) {
        guard let identity = constraintIdentity(for: sender),
              let record = constraintRegistry.record(for: identity)
        else { return }
        let alert = NSAlert()
        alert.messageText = L10n.format(
            "constraints.alert.delete.title",
            record.displayName
        )
        alert.addButton(withTitle: L10n.text("common.delete"))
        alert.addButton(withTitle: L10n.text("common.cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        editAppManagement { try constraintRegistry.clearSizes(for: identity) }
    }

    private func constraintIdentity(for sender: NSControl) -> AppConstraintIdentity? {
        guard let key = sender.identifier?.rawValue else { return nil }
        return constraintIdentitiesByControlID[key]
    }

    private func bestScreen(for frame: CGRect) -> NSScreen? {
        NSScreen.screens.max { lhs, rhs in
            let lhsArea = lhs.visibleFrame.intersection(frame)
            let rhsArea = rhs.visibleFrame.intersection(frame)
            let lhsValue = lhsArea.isNull ? 0 : lhsArea.width * lhsArea.height
            let rhsValue = rhsArea.isNull ? 0 : rhsArea.width * rhsArea.height
            return lhsValue < rhsValue
        }
    }

    @objc private func changeEdgeThreshold(_ sender: NSSlider) {
        let value = sender.doubleValue.rounded()
        settings.edgeThreshold = value
        edgeThresholdValue.stringValue = "\(Int(value)) pt"
    }

    @objc private func changeCornerBand(_ sender: NSSlider) {
        let value = sender.doubleValue.rounded()
        settings.cornerBand = value
        cornerBandValue.stringValue = "\(Int(value)) pt"
    }

    @objc private func changeSideDwellDuration(_ sender: NSSlider) {
        let value = (sender.doubleValue * 10).rounded() / 10
        settings.sideDwellDuration = value
        sideDwellDurationValue.stringValue = L10n.format("value.seconds", value)
    }

    @objc private func toggleSideDwellExpansion() {
        settings.sideDwellExpansionEnabled = sideDwellExpansionCheckbox.state == .on
        refresh()
    }

    @objc private func resetDetectionSettings() {
        settings.resetDragDetectionSettings()
        refresh()
    }

    @objc private func showAppInformation() {
        if informationWindow == nil {
            informationWindow = InitialSetupWindowController(presentation: .review)
        }
        informationWindow?.showWindow(nil)
    }

    @objc private func changeRemovalChoice(_ sender: NSPopUpButton) {
        removalDialog?.informativeText = L10n.text(AppRemovalChoice(rawValue: sender.indexOfSelectedItem) == .obsolete
                                                    ? "cleanup.obsolete_note" : "cleanup.note")
    }

    @objc private func showRemoval() {
        guard !constraintMeasurementInProgress, !constraintMeasurementOperationActive else {
            let alert = NSAlert()
            alert.messageText = L10n.text("settings.language.busy.title")
            alert.informativeText = L10n.text("cleanup.busy")
            alert.runModal()
            return
        }
        let alert = NSAlert()
        alert.messageText = L10n.text("cleanup.title")
        removalDialog = alert
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 470, height: 28))
        AppRemovalChoice.allCases.forEach { popup.addItem(withTitle: $0.title) }
        popup.target = self
        popup.action = #selector(changeRemovalChoice(_:))
        changeRemovalChoice(popup)
        alert.accessoryView = popup
        alert.addButton(withTitle: L10n.text("cleanup.cancel"))
        alert.addButton(withTitle: L10n.text("setup.continue"))
        guard alert.runModal() == .alertSecondButtonReturn,
              let choice = AppRemovalChoice(rawValue: popup.indexOfSelectedItem) else { return }
        let confirmation = NSAlert()
        confirmation.alertStyle = .warning
        confirmation.messageText = choice.title
        let domain = Bundle.main.bundleIdentifier ?? "unbundled"
        confirmation.informativeText = L10n.text(choice == .obsolete ? "cleanup.obsolete_note" : "cleanup.note") + "\n\n" + domain
            + (choice == .everything ? "\n" + Bundle.main.bundleURL.path : "")
        confirmation.addButton(withTitle: L10n.text("cleanup.cancel"))
        confirmation.addButton(withTitle: L10n.text(choice == .obsolete ? "cleanup.clean" : "cleanup.confirm"))
        guard confirmation.runModal() == .alertSecondButtonReturn else { return }
        if choice == .obsolete {
            editAppManagement { onRemoval?(choice) }
        } else {
            onRemoval?(choice)
        }
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            let requested = launchCheckbox.state == .on
            try settings.setLaunchAtLogin(requested)
            let status = SMAppService.mainApp.status
            launchCheckbox.state = status == .enabled ? .on : .off
            if requested && status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            }
        } catch {
            launchCheckbox.state = settings.launchAtLogin ? .on : .off
            let alert = NSAlert()
            alert.messageText = L10n.text("settings.general.launch_at_login.error.title")
            alert.informativeText = L10n.text(error as? InstallError == .conflict ? "launch.loginConflict" : "settings.general.launch_at_login.error.detail")
            alert.runModal()
        }
    }

    @objc private func toggleWindowPreviews() {
        // Permission may have changed since the window became active.
        guard windowPreviewsCheckbox.isEnabled, capturePreflight() else {
            updateCaptureControls(allowed: false)
            return
        }
        let enabled = windowPreviewsCheckbox.state == .on
        settings.windowPreviewsEnabled = enabled
        if !enabled { RecordingReturn.general.clear() }
        refresh()
    }

    @objc private func changeMissionControlPreviewMemoryLimit() {
        guard settings.groupPreviewAvailable else { return }
        let value = AppSettings.normalizedMissionControlPreviewMemoryLimitMiB(
            Int(previewMemoryLimitSlider.doubleValue.rounded())
        )
        settings.missionControlPreviewMemoryLimitMiB = value
        onMissionControlPreviewMemoryLimitChange?(value)
        refresh()
    }

    @objc private func toggleMissionControlLatestPreview() {
        guard settings.groupPreviewAvailable else { return }
        settings.missionControlLatestPreviewEnabled =
            missionControlLatestPreviewCheckbox.state == .on
    }

    @objc private func toggleAssistLayoutSwitching() {
        settings.assistLayoutSwitchingEnabled =
            assistLayoutSwitchingCheckbox.state == .on
        refresh()
    }

    @objc private func toggleMissionControlGroupMigration() {
        guard settings.linkedResizeEnabled else { return }
        settings.missionControlGroupMigrationEnabled =
            missionControlGroupMigrationCheckbox.state == .on
        refresh()
    }

    @objc private func clearMissionControlPreviewCache() {
        guard settings.windowPreviewsEnabled else { return }
        onMissionControlPreviewCacheClear?()
    }

    @objc private func toggleRestoreSizeOnMove() {
        settings.restoreSnappedWindowSizeOnMove = restoreSizeOnMoveCheckbox.state == .on
    }

    @objc private func toggleLinkedResize() {
        settings.linkedResizeEnabled = linkedResizeCheckbox.state == .on
        refresh()
    }

    @objc private func toggleRaiseConnectedWindowsOnClick() {
        settings.raiseConnectedWindowsOnClick = raiseConnectedWindowsOnClickCheckbox.state == .on
        refresh()
    }

    @objc private func toggleResizeCursorAdornment() {
        settings.resizeCursorAdornmentEnabled =
            resizeCursorAdornmentCheckbox.state == .on
        refresh()
    }

    @objc private func changeResizeCursorAdornmentDistance() {
        let value = resizeCursorAdornmentDistanceSlider.doubleValue.rounded()
        settings.resizeCursorAdornmentDistance = value
        refresh()
    }

    @objc private func changeLinkedResizeDisplayMode(_ sender: NSPopUpButton) {
        guard let rawValue = sender.selectedItem?.representedObject as? String,
              let mode = LinkedResizeDisplayMode(rawValue: rawValue) else {
            refresh()
            return
        }
        settings.linkedResizeDisplayMode = mode
        refresh()
    }

    @objc private func changeLinkedResizePresentationStyle(_ sender: NSPopUpButton) {
        guard let rawValue = sender.selectedItem?.representedObject as? String,
              let style = LinkedResizePresentationStyle(rawValue: rawValue) else {
            refresh()
            return
        }
        settings.linkedResizePresentationStyle = style
        refresh()
    }

    @objc private func applyWorkspaceEdgeDelay() {
        guard confirmWorkspaceMutation(
            message: L10n.text("workspace.confirm_delay.title"),
            detail: L10n.text("workspace.confirm_delay.detail")
        ) else { return }
        setWorkspaceButtonsEnabled(false)
        experimentalWorkspaceSettings.applyDelayedEdgeSwitching {
            [weak self] result in
            self?.finishWorkspaceMutation(result)
        }
    }

    @objc private func resetWorkspaceEdgeDelay() {
        guard confirmWorkspaceMutation(
            message: L10n.text("workspace.confirm_reset.title"),
            detail: L10n.text("workspace.confirm_reset.detail")
        ) else { return }
        setWorkspaceButtonsEnabled(false)
        experimentalWorkspaceSettings.restoreDefaultEdgeSwitching {
            [weak self] result in
            self?.finishWorkspaceMutation(result)
        }
    }

    private func refreshExperimentalWorkspaceState() {
        setWorkspaceButtonsEnabled(false)
        workspaceEdgeDelayStatus.stringValue = L10n.text(
            "settings.experimental.workspace.status.checking"
        )
        experimentalWorkspaceSettings.readEdgeDelay { [weak self] result in
            self?.finishWorkspaceMutation(result, showsFailureAlert: false)
        }
    }

    private func finishWorkspaceMutation(
        _ result: Result<Double?, Error>,
        showsFailureAlert: Bool = true
    ) {
        setWorkspaceButtonsEnabled(true)
        switch result {
        case .success(let value):
            if let value {
                workspaceEdgeDelayStatus.stringValue = L10n.format(
                    "settings.experimental.workspace.status.value",
                    value
                )
            } else {
                workspaceEdgeDelayStatus.stringValue = L10n.text(
                    "settings.experimental.workspace.status.default"
                )
            }
        case .failure(let error):
            workspaceEdgeDelayStatus.stringValue = L10n.text(
                "settings.experimental.workspace.status.unavailable"
            )
            guard showsFailureAlert else { return }
            let alert = NSAlert()
            alert.messageText = L10n.text("workspace.error.title")
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    private func setWorkspaceButtonsEnabled(_ enabled: Bool) {
        delayWorkspaceEdgeButton.isEnabled = enabled
        resetWorkspaceEdgeButton.isEnabled = enabled
    }

    private func confirmWorkspaceMutation(
        message: String,
        detail: String
    ) -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.text("common.change"))
        alert.addButton(withTitle: L10n.text("common.cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    @objc private func clearShortcuts() {
        settings.shortcuts = [:]
        refresh()
    }

    @objc private func clearShortcut(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
              let action = ShortcutAction(rawValue: raw) else { return }
        var shortcuts = settings.shortcuts
        shortcuts.removeValue(forKey: action)
        settings.shortcuts = shortcuts
        refresh()
    }

    @objc private func recordShortcut(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
              let action = ShortcutAction(rawValue: raw), settings.shortcutAvailable(action) else { return }
        recordingAction = action
        onShortcutRecordingChange?(true)
        sender.title = L10n.text("settings.commands.press_key")
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window, let action = self.recordingAction else { return event }
            if event.keyCode == 53 {
                self.finishRecording()
                return nil
            }
            let allowed: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
            let modifiers = event.modifierFlags.intersection(allowed)
            guard !modifiers.isEmpty else {
                NSSound.beep()
                return nil
            }
            let binding = ShortcutBinding(keyCode: UInt32(event.keyCode), modifiers: UInt32(modifiers.rawValue))
            var shortcuts = self.settings.shortcuts
            for (otherAction, otherBinding) in shortcuts where otherBinding == binding && otherAction != action {
                shortcuts.removeValue(forKey: otherAction)
            }
            shortcuts[action] = binding
            self.settings.shortcuts = shortcuts
            self.finishRecording()
            return nil
        }
    }

    private func finishRecording() {
        let wasRecording = recordingAction != nil
        recordingAction = nil
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if wasRecording { onShortcutRecordingChange?(false) }
        refresh()
    }

    private func positionScrollViewAtTop() {
        scrollGeneration += 1
        let generation = scrollGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, generation == self.scrollGeneration else { return }
            self.window?.contentView?.layoutSubtreeIfNeeded()
            guard let documentView = self.scrollView.documentView else { return }
            documentView.layoutSubtreeIfNeeded()
            let clipView = self.scrollView.contentView
            let targetOrigin = SettingsScrollGeometry.topOrigin(
                documentBounds: documentView.bounds,
                viewportBounds: clipView.bounds,
                isFlipped: documentView.isFlipped
            )
            let proposedBounds = CGRect(
                origin: targetOrigin,
                size: clipView.bounds.size
            )
            clipView.scroll(to: clipView.constrainBoundsRect(proposedBounds).origin)
            self.scrollView.reflectScrolledClipView(clipView)
        }
    }
}

private final class FlippedSettingsDocumentView: NSView {
    override var isFlipped: Bool { true }
}


private final class SettingsSidebarCategoryRow: NSTableRowView {
    private var pointerArea: NSTrackingArea?
    private var hovered = false {
        didSet { needsDisplay = true }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerArea { removeTrackingArea(pointerArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        pointerArea = area
        if let window {
            hovered = visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        }
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard hovered, !isSelected else { return }
        NSColor.labelColor.withAlphaComponent(0.045).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 10, dy: 0), xRadius: 8, yRadius: 8).fill()
    }
}

private final class SettingsSidebar: NSView {
    override func draw(_ dirtyRect: NSRect) {
        InterfacePalette.sidebar.setFill()
        bounds.intersection(dirtyRect).fill()
    }
}

private final class SettingsSidebarCell: NSTableCellView {
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            textField?.textColor = backgroundStyle == .emphasized
                ? .alternateSelectedControlTextColor : InterfacePalette.primaryText
        }
    }
}
