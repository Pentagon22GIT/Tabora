import TaboraInstallKit
import AppKit
import ApplicationServices

/// Evaluated before localization writes its defaults. A product update must not
/// turn existing users into first-time installations.
enum InstallationLifecycle {
    static let completionKey = "initialSetupCompleted"
    static let domains: Set<String> = ["dev.pent.Tabora", "dev.pent.Tabora.community"]

    static func needsSetup(domain: String?, defaults: UserDefaults = .standard,
                           hasExistingRecords: Bool = false) -> Bool {
        guard let domain, domains.contains(domain) else { return false }
        let stored = defaults.persistentDomain(forName: domain) ?? [:]
        return needsSetup(stored: stored, records: hasExistingRecords)
    }

    // Legacy detection is deliberately read-only. Persist only after journal validation.
    static func needsSetup(stored: [String: Any], records: Bool) -> Bool {
        if let completed = stored[completionKey] as? Bool { return !completed }
        return stored.isEmpty && !records
    }
}

/// Independent of the app/build version and language. Bump only when the
/// privacy/permission or other important information changes, not for layout or translation corrections.
enum AppInformationNotice {
    static let currentRevision = "2"
    static let viewedRevisionKey = "viewedAppInformationRevision"

    static func needsPresentation(domain: String?, defaults: UserDefaults = .standard,
                                  revision: String = currentRevision) -> Bool {
        guard let domain, InstallationLifecycle.domains.contains(domain) else { return false }
        return defaults.persistentDomain(forName: domain)?[viewedRevisionKey] as? String != revision
    }

    static func markViewed(defaults: UserDefaults = .standard) {
        defaults.set(currentRevision, forKey: viewedRevisionKey)
    }
}

/// The permission dialog can quit the process before the request returns.
enum RecordingReturn: String {
    case guide, general

    private static let key = "resumeAfterRecordingRequest"

    static func pending(in defaults: UserDefaults = .standard) -> Self? {
        let value = defaults.object(forKey: key)
        if let legacy = value as? Bool { return legacy ? .guide : nil }
        return (value as? String).flatMap(Self.init(rawValue:))
    }

    func save(in defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.key)
    }

    func clear(in defaults: UserDefaults = .standard) {
        if Self.pending(in: defaults) == self { defaults.removeObject(forKey: Self.key) }
    }
}

enum InstallationPresentation {
    case initialSetup, informationUpdate, review
}

final class InitialSetupWindowController: NSWindowController, NSWindowDelegate {
    private(set) var openOperations = false
    var onComplete: (() -> Void)?
    private var language: AppLanguage
    private var step = 0
    private let presentation: InstallationPresentation
    private let showsTilingHint: Bool
    private let defaults: UserDefaults
    private let languagePopup = NSPopUpButton()
    private let login = NSSwitch()
    private let previews = NSSwitch()

    init(language: AppLanguage = AppLanguage.selected(),
         presentation: InstallationPresentation = .initialSetup,
         defaults: UserDefaults = .standard,
         osMajor: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion) {
        showsTilingHint = osMajor == 15 && presentation == .initialSetup
        self.language = language
        self.presentation = presentation
        self.defaults = defaults
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: showsTilingHint ? 620 : 540),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init(window: window)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.backgroundColor = .controlBackgroundColor
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        render()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func text(_ key: String) -> String { L10n.text(key, language: language) }

    private func render() {
        guard let window else { return }
        window.title = text(presentation == .initialSetup ? "setup.title" : "information.title")
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        window.contentView = content
        content.addSubview(stack)
        let footer = NSView()
        footer.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(footer)
        NSLayoutConstraint.activate([
            footer.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 28),
            footer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -28),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -22),
            footer.heightAnchor.constraint(equalToConstant: 32),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -28),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 52),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: footer.topAnchor, constant: -20)
        ])
        func label(_ key: String, heading: Bool = false) {
            let view = NSTextField(wrappingLabelWithString: text(key))
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = heading ? 1 : 2
            view.attributedStringValue = NSAttributedString(string: text(key), attributes: [
                .font: NSFont.systemFont(ofSize: heading ? 21 : 13, weight: heading ? .semibold : .regular),
                .foregroundColor: heading ? InterfacePalette.primaryText : NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph
            ])
            view.maximumNumberOfLines = 0
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        if step == 0 {
            if presentation == .initialSetup {
                languagePopup.removeAllItems()
                for item in AppLanguage.allCases { languagePopup.addItem(withTitle: item.displayName) }
                languagePopup.selectItem(at: AppLanguage.allCases.firstIndex(of: language) ?? 0)
                languagePopup.target = self
                languagePopup.action = #selector(changeLanguage)
                label("setup.welcome", heading: true)
                stack.addArrangedSubview(languagePopup)
                stack.setCustomSpacing(20, after: languagePopup)
                label("setup.about")
            } else {
                label("information.title", heading: true)
                label("information.notice")
            }
            for (title, body) in [
                ("setup.privacy_title", "setup.privacy"),
                ("setup.license_title", "setup.license"),
                ("setup.patents_title", "setup.patents")
            ] {
                let heading = NSTextField.primaryLabel(text(title))
                heading.font = .systemFont(ofSize: 14, weight: .semibold)
                stack.addArrangedSubview(heading)
                stack.setCustomSpacing(6, after: heading)
                label(body)
            }
        } else {
            label("setup.options", heading: true)
            label("setup.permissions")
            let access = NSButton(title: text("guide.open"), target: self,
                                  action: #selector(openAccessibility))
            access.bezelStyle = .rounded
            stack.addArrangedSubview(access)
            stack.setCustomSpacing(24, after: access)
            if showsTilingHint {
                label("guide.tiling")
                stack.addArrangedSubview(NSButton(title: text("guide.desktop"), target: self, action: #selector(openDesktop)))
            }
            label("setup.optional")
            for (key, toggle) in [("settings.general.launch_at_login", login), ("settings.general.show_window_previews", previews)] {
                let title = NSTextField.primaryLabel(text(key))
                toggle.controlSize = .small
                toggle.setAccessibilityLabel(title.stringValue)
                let row = NSStackView()
                row.alignment = .centerY
                row.addView(title, in: .leading)
                row.addView(toggle, in: .trailing)
                stack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                if toggle === login {
                    let separator = NSBox()
                    separator.boxType = .separator
                    stack.addArrangedSubview(separator)
                    separator.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                }
            }
        }
        let next = NSButton(title: text(presentation == .review ? "information.close" : presentation == .informationUpdate ? "information.confirm" : step == 0 ? "setup.continue" : "setup.finish"),
                            target: self, action: #selector(advance))
        next.bezelStyle = .rounded
        next.keyEquivalent = "\r"
        next.identifier = NSUserInterfaceItemIdentifier("setup.primary")
        next.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(next)
        NSLayoutConstraint.activate([
            next.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
            next.centerYAnchor.constraint(equalTo: footer.centerYAnchor)
        ])
        if presentation == .initialSetup && step == 1 {
            let learn = NSButton(title: text("operations.learn"), target: self, action: #selector(learnMore))
            learn.bezelStyle = .rounded
            learn.translatesAutoresizingMaskIntoConstraints = false
            footer.addSubview(learn)
            NSLayoutConstraint.activate([
                learn.trailingAnchor.constraint(equalTo: next.leadingAnchor, constant: -12),
                learn.centerYAnchor.constraint(equalTo: footer.centerYAnchor)
            ])
            let back = NSButton(title: text("setup.back"), target: self, action: #selector(goBack))
            back.bezelStyle = .rounded
            back.translatesAutoresizingMaskIntoConstraints = false
            footer.addSubview(back)
            NSLayoutConstraint.activate([
                back.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
                back.centerYAnchor.constraint(equalTo: footer.centerYAnchor)
            ])
        }
    }
    @objc private func goBack() {
        guard presentation == .initialSetup, step == 1 else { return }
        step = 0
        render()
    }
    @objc private func changeLanguage() {
        language = AppLanguage.allCases[languagePopup.indexOfSelectedItem]
        render()
    }
    @objc private func openDesktop() { NSWorkspace.shared.open(SetupPanel.desktop.url) }

    @objc private func openAccessibility() {
        NSWorkspace.shared.open(WindowControlPermissionText.settingsURL)
    }
    @objc private func learnMore() { completeStep(showOperations: true) }
    @objc private func advance() { completeStep(showOperations: false) }
    private func completeStep(showOperations: Bool) {
        if presentation != .initialSetup {
            if presentation == .informationUpdate { AppInformationNotice.markViewed(defaults: defaults) }
            close()
            onComplete?()
            return
        }
        if step == 0 { step = 1; render(); return }
        // Legacy setup has no polling guide. Verify before any optional action.
        guard AXIsProcessTrusted() else {
            let alert = NSAlert()
            alert.messageText = text("guide.control")
            alert.informativeText = text("guide.controlRetry")
            alert.addButton(withTitle: text("guide.open"))
            alert.addButton(withTitle: text("guide.finder"))
            alert.addButton(withTitle: text("cleanup.cancel"))
            switch alert.runModal() {
            case .alertFirstButtonReturn: openAccessibility()
            case .alertSecondButtonReturn: NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            default: break
            }
            return
        }
        do {
            // Do not unregister a pre-existing login item when the default is OFF.
            if login.state == .on { try AppSettings.shared.setLaunchAtLogin(true) }
        } catch {
            let alert = NSAlert()
            alert.messageText = text("settings.general.launch_at_login.error.title")
            alert.informativeText = error as? InstallError == .conflict ? text("launch.loginConflict") : error.localizedDescription
            alert.runModal()
            return
        }
        AppSettings.shared.windowPreviewsEnabled = previews.state == .on
        AppLanguage.persist(language, defaults: defaults)
        L10n.language = language
        defaults.set(true, forKey: InstallationLifecycle.completionKey)
        AppInformationNotice.markViewed(defaults: defaults)
        if previews.state == .on && !CGPreflightScreenCaptureAccess() {
            _ = CGRequestScreenCaptureAccess()
        }
        openOperations = showOperations
        close()
        onComplete?()
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if presentation == .initialSetup {
            // Setup remains pending until optional choices are explicitly applied.
            NSApplication.shared.terminate(nil)
        } else if presentation == .informationUpdate {
            // This is an informational notice, not a license acceptance gate.
            // Dismissing it allows normal startup without changing permissions.
            AppInformationNotice.markViewed(defaults: defaults)
            onComplete?()
        }
        return true
    }
}
