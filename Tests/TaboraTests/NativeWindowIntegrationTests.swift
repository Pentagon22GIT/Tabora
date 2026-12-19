import SwiftUI
import ScreenCaptureKit
import AppKit
import XCTest
@testable import Tabora

final class NativeWindowIntegrationTests: XCTestCase {
    func testInformationUpdateAndReadOnlyReviewHaveDifferentWriteBoundaries() throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.finishLaunching()
        for presentation in [InstallationPresentation.informationUpdate, .review] {
            let defaults = MemoryInstallationDefaults()
            defaults.set(true, forKey: "windowPreviewsEnabled")
            defaults.set("ja", forKey: "appLanguage")
            let window = InitialSetupWindowController(language: .english,
                presentation: presentation, defaults: defaults)
            var finished = false
            window.onComplete = { finished = true }
            XCTAssertNil(defaults.values[AppInformationNotice.viewedRevisionKey])
            window.perform(NSSelectorFromString("advance"))
            XCTAssertTrue(finished)
            XCTAssertEqual(defaults.values["windowPreviewsEnabled"] as? Bool, true)
            XCTAssertEqual(defaults.values["appLanguage"] as? String, "ja")
            XCTAssertNil(defaults.values[InstallationLifecycle.completionKey])
            XCTAssertEqual(defaults.values[AppInformationNotice.viewedRevisionKey] as? String,
                presentation == .informationUpdate ? AppInformationNotice.currentRevision : nil)
        }
    }

    func testDismissingInformationAllowsStartupWithoutAcceptingTermsOrChangingOptions() throws {
        let defaults = MemoryInstallationDefaults()
        defaults.set(false, forKey: "windowPreviewsEnabled")
        let controller = InitialSetupWindowController(language: .japanese,
            presentation: .informationUpdate, defaults: defaults)
        var started = false
        controller.onComplete = { started = true }
        XCTAssertTrue(controller.windowShouldClose(try XCTUnwrap(controller.window)))
        XCTAssertTrue(started)
        XCTAssertFalse(AppInformationNotice.needsPresentation(domain: "dev.pent.Tabora", defaults: defaults))
        XCTAssertEqual(defaults.values["windowPreviewsEnabled"] as? Bool, false)
        XCTAssertNil(defaults.values[InstallationLifecycle.completionKey])
        controller.close()
    }

    func testConstraintMeasurementRetiresOnlyTheMeasuredWindowsGroup() throws {
        let controller = SnapController()
        defer { controller.stop() }
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        func makeGroup(_ prefix: String) throws -> SnapGroup {
            let placements = [SnapZone.leftHalf, .rightHalf].enumerated().map { index, zone in
                SplitPlacementGeometry(stableIdentity: "\(prefix)-\(index)", zone: zone,
                                       frame: zone.frame(in: bounds))
            }
            return try XCTUnwrap(controller.explicitGroupStore.reconcileAfterLayoutMutation(
                preferredMemberID: placements[0].stableIdentity, displayID: CGMainDisplayID(),
                placements: placements, detachedConnections: []))
        }
        let measured = try makeGroup("measured")
        let other = try makeGroup("other")
        XCTAssertTrue(controller.beginConstraintMeasurement(windowIdentity: "measured-0"))
        XCTAssertNotNil(controller.explicitGroupStore.group(id: measured.id))
        controller.endConstraintMeasurement()
        XCTAssertNil(controller.explicitGroupStore.group(id: measured.id))
        XCTAssertNotNil(controller.explicitGroupStore.group(id: other.id))
        XCTAssertNil(controller.measuredGroup)
    }

    // Observe only this test process. Keep this independent of the production
    // layer-zero policy so the oracle can inspect a real floating proxy panel.
    private func observedImage(_ id: CGWindowID) throws -> CGImage {
        guard #available(macOS 14, *) else { throw XCTSkip("Screenshot oracle requires macOS 14") }
        let ready = expectation(description: "Read owned test window")
        var result: CGImage?
        Task {
            defer { ready.fulfill() }
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
                  let window = content.windows.first(where: { $0.windowID == id && $0.owningApplication?.processID == getpid() }) else { return }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let config = SCStreamConfiguration()
            config.width = Int(window.frame.width)
            config.height = Int(window.frame.height)
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            result = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }
        wait(for: [ready], timeout: 5)
        return try XCTUnwrap(result)
    }

    func testScopedScreenshotUsesPlannedPixelsAndRechecksAuthorization() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 320, height: 200),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.backgroundColor = .systemBlue
        window.orderFrontRegardless()
        window.displayIfNeeded()
        defer { window.close() }
        let id = CGWindowID(window.windowNumber)
        let plan = PreviewFullSizeRequest(ownerPID: getpid(), windowSize: window.frame.size,
                                          targetPixelSize: CGSize(width: 160, height: 100))
        let finished = expectation(description: "Scoped window screenshot")
        DispatchQueue.global().async {
            XCTAssertNil(WindowPreviewCaptureService.capture(for: id, capacityWait: 0.1, expectedOwnerPID: getpid() + 1))
            var checks = 0
            let rejected = WindowPreviewCaptureService.capture(for: id, capacityWait: 0.1, expectedOwnerPID: getpid()) {
                checks += 1
                return checks == 1
            }
            XCTAssertNil(rejected)
            XCTAssertGreaterThanOrEqual(checks, 2, "A revoked request must be rechecked and rejected")
            let captured = WindowPreviewCaptureService.capture(for: id, capacityWait: 0.45, fullSizeRequest: plan)
            XCTAssertEqual(captured?.width, 160)
            XCTAssertEqual(captured?.height, 100)
            finished.fulfill()
        }
        wait(for: [finished], timeout: 10)
    }

    func testPendingCaptureCheckCannotReactivatePreviewsAfterRemovalStarts() throws {
        _ = NSApplication.shared
        let domain = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = AppSettings(defaults: defaults)
        settings.windowPreviewsEnabled = true
        let controller = SnapController(settings: settings)
        controller.isControllerRunning = true
        let pending = expectation(description: "capture check started")
        let returned = expectation(description: "capture check returned")
        let release = DispatchSemaphore(value: 0)
        controller.reconcilePreviewAccess {
            pending.fulfill()
            _ = release.wait(timeout: .now() + 3)
            returned.fulfill()
            return true
        }
        wait(for: [pending], timeout: 2)
        XCTAssertTrue(controller.prepareForRemoval())
        release.signal()
        wait(for: [returned], timeout: 2)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertFalse(controller.isControllerRunning)
        XCTAssertFalse(controller.previewAccessGranted)
    }

    func testPickerRevocationReplacesDisplayedPixelsWithoutClosingSelection() throws {
        let app = NSApplication.shared
        let existing = Set(app.windows.map(ObjectIdentifier.init))
        let domain = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = AppSettings(defaults: defaults)
        settings.windowPreviewsEnabled = true
        let controller = SnapController(settings: settings)
        controller.isControllerRunning = true
        controller.isApplicationUIVisible = true
        let picker = controller.picker
        defer { picker.hide() }
        func observePermission(_ granted: Bool) {
            controller.reconcilePreviewAccess(preflight: { granted })
            let end = Date().addingTimeInterval(2)
            while controller.previewAccessGranted != granted && Date() < end {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            XCTAssertEqual(controller.previewAccessGranted, granted)
        }
        observePermission(true)
        let frame = CGRect(x: 100, y: 100, width: 420, height: 320)
        let icon = try XCTUnwrap(NSImage(systemSymbolName: "app", accessibilityDescription: nil))
        let candidate = ManagedWindow(element: AXUIElementCreateApplication(getpid()), pid: getpid(),
            title: "Owned fixture", appIcon: icon, frame: frame, isMinimized: false,
            isFullscreen: false, cgWindowID: 7)
        let image = try XCTUnwrap(icon.cgImage(forProposedRect: nil, context: nil, hints: nil))
        picker.show(windowsByZone: [.leftHalf: [candidate]], zoneFrames: [.leftHalf: frame],
                    previewProvider: { _, _ in image }, onCancel: {}, onSelect: { _, _ in })
        let views = app.windows.filter { !existing.contains(ObjectIdentifier($0)) }
            .compactMap(\.contentView).flatMap(descendants).compactMap { $0 as? NSImageView }
        let placeholder = try XCTUnwrap(views.first { $0.image === icon })
        let preview = try XCTUnwrap(views.first { $0 !== placeholder })
        let cutoff = Date().addingTimeInterval(2)
        while preview.image == nil && Date() < cutoff {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertNotNil(preview.image)
        observePermission(false)
        XCTAssertNil(preview.image)
        XCTAssertFalse(placeholder.isHidden)
        XCTAssertTrue(picker.isVisible)
        observePermission(true)
        let reacquired = Date().addingTimeInterval(2)
        while preview.image == nil && Date() < reacquired {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertNotNil(preview.image)
        // Hold one physical permission probe beyond its deadline. The watchdog
        // must clear already displayed pixels without queuing a second OS call.
        let release = DispatchSemaphore(value: 0)
        controller.reconcilePreviewAccess { _ = release.wait(timeout: .now() + 5); return true }
        RunLoop.main.run(until: Date().addingTimeInterval(3.1))
        controller.reconcilePreviewAccess { XCTFail("overlapping permission probe"); return true }
        XCTAssertFalse(controller.previewAccessGranted)
        release.signal()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertFalse(controller.previewAccessGranted)
        XCTAssertNil(preview.image)
        XCTAssertFalse(placeholder.isHidden)
        XCTAssertTrue(picker.isVisible)
        observePermission(true)
        let restored = Date().addingTimeInterval(2)
        while preview.image == nil && Date() < restored {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertNotNil(preview.image)
        settings.windowPreviewsEnabled = false
        controller.reconcilePreviewAccess(preflight: { XCTFail("OFF must skip OS probe"); return true })
        XCTAssertNil(preview.image)
        XCTAssertFalse(placeholder.isHidden)
        XCTAssertTrue(picker.isVisible)
    }

    func testPickerReloadRequestsNewPhysicalWindowForSameAXCard() throws {
        _ = NSApplication.shared
        let picker = WindowPickerPanel()
        defer { picker.hide() }
        let frame = CGRect(x: 200, y: 200, width: 400, height: 300)
        let icon = try XCTUnwrap(NSImage(systemSymbolName: "app", accessibilityDescription: nil))
        let image = try XCTUnwrap(icon.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let first = ManagedWindow(element: AXUIElementCreateApplication(getpid()), pid: getpid(),
            title: "Sample", appIcon: icon, frame: frame, isMinimized: false, isFullscreen: false, cgWindowID: 17)
        let replacement = first.replacingCGWindowID(18)
        let initial = expectation(description: "First physical card")
        let next = expectation(description: "New physical card")
        picker.show(windowsByZone: [.leftHalf: [first]], zoneFrames: [.leftHalf: frame],
            previewProvider: { subject, _ in
                XCTAssertEqual(subject.pid, getpid())
                switch subject.windowID {
                case 17: initial.fulfill()
                case 18: next.fulfill()
                default: XCTFail("Unexpected preview subject")
                }
                return image
            }, onCancel: {}, onSelect: { _, _ in })
        wait(for: [initial], timeout: 2)
        XCTAssertTrue(picker.updateLayout(windowsByZone: [.leftHalf: [replacement]],
            zoneFrames: [.leftHalf: frame], onCancel: {}, onSelect: { _, _ in }))
        wait(for: [next], timeout: 2)
    }

    private func descendants(_ view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap(descendants)
    }

    func testGeneralPreviewSwitchRequiresAccessAndNeverRequestsIt() throws {
        _ = NSApplication.shared
        let domain = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = AppSettings(defaults: defaults)
        settings.windowPreviewsEnabled = true
        var allowed = false
        let controller = SettingsWindowController(settings: settings, capturePreflight: { allowed })
        controller.onShowGuide = { _ in XCTFail("Preview switch opened the permission guide") }
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        let root = try XCTUnwrap(window.contentView)
        let preview = try XCTUnwrap(descendants(root).compactMap { $0 as? SettingsSwitch }
            .first { $0.title == L10n.text("settings.general.show_window_previews") })
        func activate(_ access: Bool) {
            allowed = access
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        }
        XCTAssertFalse(preview.isEnabled)
        XCTAssertEqual(preview.state, .off)
        XCTAssertTrue(settings.windowPreviewsEnabled)
        activate(true)
        XCTAssertTrue(preview.isEnabled)
        XCTAssertEqual(preview.state, .on)
        allowed = false // Revoked between display and click.
        preview.state = .off
        XCTAssertTrue(preview.control.sendAction(preview.action, to: preview.target))
        XCTAssertFalse(preview.isEnabled)
        XCTAssertTrue(settings.windowPreviewsEnabled)
        activate(true)
        preview.state = .off
        XCTAssertTrue(preview.control.sendAction(preview.action, to: preview.target))
        XCTAssertFalse(settings.windowPreviewsEnabled)
        activate(false)
        XCTAssertFalse(preview.isEnabled)
        activate(true)
        XCTAssertEqual(preview.state, .off)
        allowed = false
        preview.state = .on
        XCTAssertTrue(preview.control.sendAction(preview.action, to: preview.target))
        XCTAssertFalse(preview.isEnabled)
        XCTAssertEqual(preview.state, .off)
        XCTAssertFalse(settings.windowPreviewsEnabled)
        activate(true)
        preview.state = .on
        XCTAssertTrue(preview.control.sendAction(preview.action, to: preview.target))
        XCTAssertTrue(settings.windowPreviewsEnabled)
        activate(false)
        XCTAssertFalse(preview.isEnabled)
        XCTAssertEqual(preview.state, .off)
    }

    private func selectGesturePage(_ root: NSView) throws -> [SettingsSwitch] {
        let table = try XCTUnwrap(descendants(root).compactMap { $0 as? NSTableView }.first)
        table.selectRowIndexes(IndexSet(integer: 8), byExtendingSelection: false)
        root.layoutSubtreeIfNeeded()
        let controls = descendants(root).compactMap { $0 as? SettingsSwitch }
        return try ["settings.gesture.snap", "settings.gesture.maximize", "settings.split_lock"].map { key in
            try XCTUnwrap(controls.first { $0.title == L10n.text(key) })
        }
    }

    func testGestureSettingsAlignSwitchesAndPreserveDependencies() throws {
        _ = NSApplication.shared
        let controller = SettingsWindowController()
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        let root = try XCTUnwrap(window.contentView)
        let controls = try selectGesturePage(root)
        let parent = controls[0]
        let row = try XCTUnwrap(descendants(root).compactMap { $0 as? SettingsRow }.first { row in
            row.arrangedSubviews.contains { ($0 as? SettingsSwitch)?.title == L10n.text("settings.gesture.reassign") }
        })
        XCTAssertTrue(row.arrangedSubviews.contains { ($0 as? NSTextField)?.stringValue == L10n.text("settings.gesture.reassign.note") })
        let position = parent.convert(parent.bounds, to: root)
        XCTAssertGreaterThan(position.width, 0)
        XCTAssertLessThanOrEqual(position.maxX, root.bounds.maxX)
        for child in controls.dropFirst() {
            XCTAssertEqual(child.convert(child.bounds, to: root).minX, position.minX, accuracy: 1)
            XCTAssertEqual(child.isEnabled, parent.state == .on)
        }
    }

    func testGestureCheckboxesPersistAcrossParentToggleAndWindowRecreation() throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let keys = ["gestureSnapEnabled", "maximizeOnUpwardGesture", "splitLockEnabled"]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
        keys.forEach { defaults.set(false, forKey: $0) }
        func controls(_ controller: SettingsWindowController) throws -> [NSSwitch] {
            try selectGesturePage(XCTUnwrap(controller.window?.contentView)).map(\.control)
        }
        func click(_ control: NSSwitch) {
            control.state = control.state == .on ? .off : .on
            XCTAssertTrue(control.sendAction(control.action, to: control.target))
        }
        let controller = SettingsWindowController()
        defer { controller.window?.close() }
        let checkboxes = try controls(controller)
        for checkbox in checkboxes { click(checkbox) }
        XCTAssertTrue(keys.allSatisfy { defaults.bool(forKey: $0) })
        click(checkboxes[0])
        XCTAssertTrue(checkboxes.dropFirst().allSatisfy { !$0.isEnabled && $0.state == .on })
        XCTAssertTrue(keys.dropFirst().allSatisfy { defaults.bool(forKey: $0) })
        let reopened = SettingsWindowController()
        defer { reopened.window?.close() }
        let restored = try controls(reopened)
        click(restored[0])
        XCTAssertTrue(restored.allSatisfy { $0.isEnabled && $0.state == .on })
    }

    func testRebuildingAppManagementReleasesOldDisclosure() throws {
        _ = NSApplication.shared
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let registry = AppConstraintRegistry(store: ConstraintStore(fileURL: file))
        let id = AppConstraintIdentity(kind: .nativeApplication, bundleIdentifier: "test.App", signingRequirement: "test")
        try registry.registerApp(identity: id, displayName: "Example")
        let controller = SettingsWindowController(constraintRegistry: registry)
        defer { controller.close() }
        let root = try XCTUnwrap(controller.window?.contentView)
        func disclosure(in view: NSView) -> AppDisclosure? {
            if let button = view as? AppDisclosure { return button }
            for child in view.subviews {
                if let button = disclosure(in: child) { return button }
            }
            return nil
        }
        weak var old: AppDisclosure?
        try autoreleasepool {
            controller.navigate(to: .page(.tabRecords))
            old = try XCTUnwrap(disclosure(in: root))
            old?.performClick(nil)
            controller.navigate(to: .page(.tabRecords))
            XCTAssertTrue(try XCTUnwrap(disclosure(in: root)).expanded)
        }
        XCTAssertNil(old)
    }

    func testAppManagementRowsAndMultipleDeletionInEveryLanguageAndAppearance() throws {
        _ = NSApplication.shared
        let originalLanguage = L10n.language
        defer { L10n.language = originalLanguage }
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews + view.subviews.flatMap(descendants)
        }
        for language in AppLanguage.allCases {
            L10n.language = language
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: file) }
            let registry = AppConstraintRegistry(store: ConstraintStore(fileURL: file))
            let ids = ["Illustrator", "Safari", "Preview"].map {
                AppConstraintIdentity(kind: .nativeApplication, bundleIdentifier: $0, signingRequirement: $0)
            }
            for id in ids { try registry.registerApp(identity: id, displayName: id.bundleIdentifier) }
            registry.applyExplicitMeasurement([.minWidth: 500], identity: ids[1], displayName: "Safari")
            _ = registry.observeConfirmedRejection(ConfirmedConstraintRejection(identity: ids[1],
                displayName: "Safari", bound: .minWidth, acceptedValue: 600,
                measurementEpsilon: 1, operationGeneration: 1), popupEnabled: true)
            let controller = SettingsWindowController(constraintRegistry: registry)
            defer { controller.close() }
            let window = try XCTUnwrap(controller.window)
            let root = try XCTUnwrap(window.contentView)
            let table = try XCTUnwrap(descendants(root).compactMap { $0 as? NSTableView }.first)
            for row in 0..<table.numberOfRows where table.delegate?.tableView?(table, shouldSelectRow: row) == true {
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                if descendants(root).contains(where: { ($0 as? NSButton)?.action == NSSelectorFromString("toggleAppDeletion") }) { break }
            }
            func button(_ selector: String) throws -> NSButton {
                try XCTUnwrap(descendants(root).compactMap { $0 as? NSButton }.first { $0.action == NSSelectorFromString(selector) })
            }
            func inclusionSwitches() -> [SettingsSwitch] {
                descendants(root).compactMap { $0 as? SettingsSwitch }.filter { $0.title == L10n.text("apps.include") }
            }
            let disclosures = descendants(root).compactMap { $0 as? AppDisclosure }
            XCTAssertEqual(disclosures.count, 3)
            XCTAssertTrue(disclosures.allSatisfy { !$0.expanded })
            root.layoutSubtreeIfNeeded()
            let row = try XCTUnwrap(disclosures.first?.superview)
            let collapsed = row.frame.height
            XCTAssertLessThan(collapsed, 60)
            XCTAssertTrue(inclusionSwitches().isEmpty)
            for disclosure in disclosures { disclosure.performClick(nil) }
            root.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(row.frame.height, collapsed + 80)
            disclosures[0].performClick(nil)
            root.layoutSubtreeIfNeeded()
            XCTAssertEqual(row.frame.height, collapsed, accuracy: 1)
            disclosures[0].performClick(nil)
            XCTAssertTrue(disclosures.allSatisfy(\.expanded))
            XCTAssertEqual(inclusionSwitches().map(\.state), [.on, .on, .on])
            func setInclusion(_ state: NSControl.StateValue) throws {
                let toggle = try XCTUnwrap(inclusionSwitches().first)
                toggle.state = state
                XCTAssertTrue(toggle.control.sendAction(toggle.control.action, to: toggle.control.target))
                XCTAssertTrue(inclusionSwitches().first?.control === toggle.control)
                XCTAssertEqual(inclusionSwitches().first?.state, state)
            }
            let option = try XCTUnwrap(descendants(root).compactMap { $0 as? NSButton }.first {
                $0.action == NSSelectorFromString("changeInputRestriction:") && $0.tag == 0
            })
            option.performClick(nil)
            XCTAssertTrue(registry.record(for: ids[0])?.excludes(.gesture) == true)
            try setInclusion(.off)
            XCTAssertFalse(option.isEnabled)
            XCTAssertEqual(option.state, .on)
            XCTAssertEqual(registry.record(for: ids[0])?.snapExcluded, true)
            try setInclusion(.on)
            XCTAssertTrue(option.isEnabled)
            XCTAssertEqual(option.state, .on)
            XCTAssertNotEqual(registry.record(for: ids[0])?.snapExcluded, true)
            func capturePreview(_ name: String) throws {
                guard language == .japanese, let folder = ProcessInfo.processInfo.environment["TABORA_MANAGEMENT_PREVIEW"] else { return }
                window.orderFrontRegardless()
                window.displayIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.15))
                let capture = Process()
                capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                capture.arguments = ["-xo", "-l", String(window.windowNumber),
                                     URL(fileURLWithPath: folder).appendingPathComponent(name + ".png").path]
                try capture.run()
                capture.waitUntilExit()
                XCTAssertEqual(capture.terminationStatus, 0)
            }
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                window.appearance = NSAppearance(named: appearance)
                root.layoutSubtreeIfNeeded()
                func label(_ title: String, in view: NSView) throws -> NSTextField {
                    try XCTUnwrap(descendants(view).compactMap { $0 as? NSTextField }.first { $0.stringValue == title })
                }
                // AppKit's label and symbol frames include different drawing margins.
                func frame(_ view: NSView) -> CGRect {
                    view.superview!.convert(view.alignmentRect(forFrame: view.frame), to: root)
                }
                let heading = try label(L10n.text("settings.constraints.confirm_new"), in: root)
                let leading = frame(heading).minX
                for disclosure in disclosures {
                    let container = try XCTUnwrap(disclosure.superview)
                    let name = try label(try XCTUnwrap(disclosure.toolTip), in: disclosure)
                    let arrow = try XCTUnwrap(disclosure.subviews.compactMap { $0 as? NSImageView }.first)
                    XCTAssertEqual(frame(name).minX, leading, accuracy: 1)
                    let marginCenter = (frame(container).minX + leading) / 2
                    XCTAssertEqual(frame(arrow).midX, marginCenter + 2, accuracy: 0.5)
                    XCTAssertLessThan(frame(arrow).maxX, leading)
                    for key in ["apps.include", "apps.sizes"] {
                        let text = try label(L10n.text(key), in: container)
                        XCTAssertEqual(frame(text).minX, leading, accuracy: 1)
                    }
                }
                for selector in ["addManagedApp", "acquireConstraintSizes:", "toggleAppDeletion", "deleteConstraintRecord:"] {
                    let control = try button(selector)
                    let rect = control.convert(control.bounds, to: root)
                    XCTAssertGreaterThan(rect.width, 0)
                    XCTAssertGreaterThanOrEqual(rect.minX, 206)
                    XCTAssertLessThanOrEqual(rect.maxX, root.bounds.maxX)
                    XCTAssertGreaterThanOrEqual(control.bounds.width + 2, control.intrinsicContentSize.width)
                }
                try exportReview(root, language.rawValue + "-" + appearance.rawValue + "-apps")
                try capturePreview(appearance.rawValue)
            }
            if language == .japanese {
                let reviewRow = try XCTUnwrap(descendants(root).compactMap { $0 as? SettingsRow }.first { row in
                    descendants(row).contains { ($0 as? NSTextField)?.stringValue == "Safari" + L10n.text("settings.constraints.needs_review_suffix") }
                })
                let inspect = try XCTUnwrap(descendants(reviewRow).compactMap { $0 as? NSButton }.first {
                    $0.action == NSSelectorFromString("inspectConstraintRecord:")
                })
                var inspected = false
                DispatchQueue.main.async {
                    if let content = NSApp.modalWindow?.contentView,
                       let grid = descendants(content).compactMap({ $0 as? NSGridView }).first {
                        let status = grid.cell(atColumnIndex: 2, rowIndex: 0).contentView as? NSTextField
                        XCTAssertEqual(status?.stringValue, L10n.text("apps.review"))
                        for row in 1..<4 {
                            XCTAssertEqual((grid.cell(atColumnIndex: 2, rowIndex: row).contentView as? NSTextField)?.stringValue, "")
                        }
                        inspected = true
                    }
                    NSApp.abortModal()
                }
                _ = inspect.sendAction(inspect.action, to: inspect.target)
                XCTAssertTrue(inspected)
                XCTAssertEqual(registry.limits(for: ids[1]).minWidth, 500)
                XCTAssertEqual(registry.record(for: ids[1])?.verificationRequiredBounds, [.minWidth])
            }
            try button("toggleAppDeletion").performClick(nil)
            let confirm = try button("deleteSelectedApps")
            XCTAssertFalse(confirm.isEnabled)
            let choose = descendants(root).compactMap { $0 as? NSButton }.filter { $0.action == NSSelectorFromString("selectAppForDeletion:") }
            XCTAssertEqual(choose.count, 3)
            for box in choose where box.title != "Safari" { box.performClick(nil) }
            XCTAssertEqual(confirm.title, L10n.format("apps.delete_count", 2))
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                window.appearance = NSAppearance(named: appearance)
                root.layoutSubtreeIfNeeded()
                let footer = confirm.convert(confirm.bounds, to: root)
                for box in choose {
                    let row = try XCTUnwrap(box.superview as? SettingsRow)
                    let frame = row.convert(row.bounds, to: root)
                    XCTAssertGreaterThanOrEqual(frame.height, 40)
                    XCTAssertFalse(frame.intersects(footer))
                    XCTAssertLessThanOrEqual(abs(frame.maxX - footer.maxX), 2)
                }
                try capturePreview("removal-" + appearance.rawValue)
            }
            confirm.performClick(nil)
            XCTAssertEqual(registry.records.map(\.identity), [ids[1]])
        }
    }

    func testRemovalDialogRoutesCleanupAndAppManagementResetSeparately() throws {
        _ = NSApplication.shared
        let controller = SettingsWindowController()
        defer { controller.close() }
        var selected: [AppRemovalChoice] = []
        controller.onRemoval = { selected.append($0) }
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews + view.subviews.flatMap(descendants)
        }
        for choice in [AppRemovalChoice.obsolete, .constraints] {
            var stage = 0
            let deadline = Date().addingTimeInterval(3)
            let driver = Timer(timeInterval: 0.03, repeats: true) { timer in
                guard let content = NSApp.modalWindow?.contentView else { return }
                if Date() >= deadline {
                    timer.invalidate()
                    NSApp.abortModal()
                    return
                }
                if stage == 0, let popup = descendants(content).compactMap({ $0 as? NSPopUpButton }).first {
                    XCTAssertEqual(popup.itemTitles, AppRemovalChoice.allCases.map(\.title))
                    popup.selectItem(at: choice.rawValue)
                    _ = popup.sendAction(popup.action, to: popup.target)
                    stage = 1
                    NSApp.stopModal(withCode: .alertSecondButtonReturn)
                } else if stage == 1, descendants(content).compactMap({ $0 as? NSButton }).contains(where: {
                    $0.title == L10n.text(choice == .obsolete ? "cleanup.clean" : "cleanup.confirm")
                }) {
                    stage = 2
                    timer.invalidate()
                    NSApp.stopModal(withCode: .alertSecondButtonReturn)
                }
            }
            RunLoop.main.add(driver, forMode: .modalPanel)
            _ = controller.perform(NSSelectorFromString("showRemoval"))
            driver.invalidate()
            XCTAssertEqual(stage, 2)
        }
        XCTAssertEqual(selected, [.obsolete, .constraints])
    }

    func testShortcutRecordingEndsWhenSettingsLoseKeyboardFocus() throws {
        let controller = SettingsWindowController()
        controller.show()
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews + view.subviews.flatMap(descendants)
        }
        let root = try XCTUnwrap(window.contentView)
        let navigation = try XCTUnwrap(descendants(root).compactMap { $0 as? NSTableView }.first)
        var changes: [Bool] = []
        controller.onShortcutRecordingChange = { changes.append($0) }
        for row in 0..<navigation.numberOfRows where navigation.delegate?.tableView?(navigation, shouldSelectRow: row) == true {
            navigation.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            if let button = descendants(root).compactMap({ $0 as? NSButton }).first(where: {
                $0.action == NSSelectorFromString("recordShortcut:") && $0.isEnabled
            }) {
                XCTAssertTrue(button.sendAction(button.action, to: button.target))
                break
            }
        }
        XCTAssertEqual(changes, [true])
        // XCTest may run without owning system keyboard focus. Deliver AppKit's
        // delegate notification to the actual recorder after its button action.
        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
        XCTAssertEqual(changes, [true, false])
        XCTAssertTrue(window.isVisible)
    }

    func testSettingsTitleUsesBundledFontAndHasSystemFallback() throws {
        _ = NSApplication.shared
        let controller = SettingsWindowController()
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        func titles(in view: NSView) -> [NSTextField] {
            view.subviews.compactMap { $0 as? NSTextField } + view.subviews.flatMap(titles)
        }
        let fields = titles(in: try XCTUnwrap(window.contentView))
        let branded = fields.filter { $0.font?.fontName == "TaboraFont-Regular" }
        XCTAssertEqual(branded.map(\.stringValue), ["Tabora"])
        let title = try XCTUnwrap(branded.first)
        let sidebar = try XCTUnwrap(title.superview)
        let version = try XCTUnwrap(sidebar.subviews.compactMap { $0 as? NSTextField }.first { $0 !== title })
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(title.font?.pointSize, 20)
        XCTAssertGreaterThanOrEqual(title.bounds.width, title.attributedStringValue.size().width)
        XCTAssertGreaterThanOrEqual(title.bounds.height, title.attributedStringValue.size().height)
        XCTAssertLessThan(title.frame.maxX, version.frame.minX)
        XCTAssertTrue(sidebar.bounds.contains(version.frame))
        let fallback = NSFont.systemFont(ofSize: 20, weight: .semibold)
        XCTAssertEqual(SettingsTitleFont.load(from: nil), fallback)
        XCTAssertEqual(SettingsTitleFont.load(from: URL(fileURLWithPath: #filePath)), fallback)
    }

    func testSettingsPreviewLifecycle() throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        let controller = SettingsWindowController()
        let window = try XCTUnwrap(controller.window)
        window.animationBehavior = .none
        defer { window.close() }
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews + view.subviews.flatMap(descendants)
        }
        let root = try XCTUnwrap(window.contentView)
        let table = try XCTUnwrap(descendants(root).compactMap { $0 as? NSTableView }.first)
        controller.show()
        // General is the first selectable category, shared resize the second.
        let categories = (0..<table.numberOfRows).filter {
            table.delegate?.tableView?(table, shouldSelectRow: $0) == true
        }
        table.selectRowIndexes(IndexSet(integer: categories[1]), byExtendingSelection: false)
        let rows = descendants(root).compactMap { $0 as? SettingsRow }.filter { $0.onEnter != nil }
        let selected = try XCTUnwrap(rows.last)
        selected.onEnter?()
        let alternate = try XCTUnwrap(rows.first { $0 !== selected })
        let selectAlternate = try XCTUnwrap(alternate.onEnter)
        // AppKit can deliver tracking callbacks directly during deminiaturization.
        // Keep pointer selection independent of the focus and lifecycle checks.
        for row in rows { row.onEnter = nil }
        func dispatchFocusEvents() {
            // XCTest drives the run loop but does not dispatch AppKit focus events.
            let deadline = Date().addingTimeInterval(0.75)
            while Date() < deadline {
                if let event = NSApp.nextEvent(matching: .any, until: deadline, inMode: .default, dequeue: true) {
                    NSApp.sendEvent(event)
                }
            }
        }
        func check(_ hosts: Int, running: Bool = true, line: UInt = #line) {
            dispatchFocusEvents()
            let previews = descendants(root).compactMap { $0 as? NSHostingView<OperationPreview> }
            XCTAssertEqual(previews.count, hosts, line: line)
            if let preview = previews.first {
                XCTAssertEqual(preview.rootView.playback.running, running, line: line)
                XCTAssertTrue(preview.superview?.subviews.contains {
                    ($0 as? NSTextField)?.stringValue == preview.rootView.title
                } == true, line: line)
            }
        }
        dispatchFocusEvents()
        guard NSApp.isActive else {
            throw XCTSkip("The real keyboard-focus test needs foreground access to the desktop")
        }
        check(1)
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 160, height: 100),
                             styleMask: .titled, backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        let original = try XCTUnwrap(descendants(root).compactMap { $0 as? NSHostingView<OperationPreview> }.first)
        other.makeKeyAndOrderFront(nil)
        check(1, running: false)
        XCTAssertTrue(original.isDescendant(of: root))
        func frozenFrame() throws -> Data {
            let image = try XCTUnwrap(original.bitmapImageRepForCachingDisplay(in: original.bounds))
            original.cacheDisplay(in: original.bounds, to: image)
            var colors = Set<NSColor>()
            for y in stride(from: 0, to: image.pixelsHigh, by: 6) {
                for x in stride(from: 0, to: image.pixelsWide, by: 6) {
                    if let color = image.colorAt(x: x, y: y), color.alphaComponent > 0.1 {
                        colors.insert(color)
                    }
                }
            }
            XCTAssertGreaterThan(colors.count, 2, "The inactive example should not be blank")
            return try XCTUnwrap(image.representation(using: .png, properties: [:]))
        }
        let frame = try frozenFrame()
        dispatchFocusEvents()
        XCTAssertEqual(try frozenFrame(), frame)
        let frozen = original.rootView.playback
        XCTAssertEqual(frozen.elapsed(at: Date()), frozen.elapsed(at: Date().addingTimeInterval(60)))
        XCTAssertTrue(window.isVisible)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        check(1)
        XCTAssertTrue(selected.showsPreview)
        XCTAssertTrue(original.isDescendant(of: root))
        window.miniaturize(nil)
        check(1, running: false)
        window.deminiaturize(nil)
        // Restoring an accessory window need not return keyboard focus to its app.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        check(1)
        XCTAssertTrue(selected.showsPreview)
        // A new row entry after restoring the window should replace the frozen example.
        alternate.onEnter = selectAlternate
        let entry = try XCTUnwrap(NSEvent.enterExitEvent(
            with: .mouseEntered, location: alternate.convert(NSPoint.zero, to: nil),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1,
            trackingNumber: 0, userData: nil))
        alternate.mouseEntered(with: entry)
        XCTAssertTrue(alternate.showsPreview)
        XCTAssertFalse(selected.showsPreview)
        XCTAssertFalse(original.isDescendant(of: root))
        check(1)
        window.close()
        check(0)
        controller.show()
        check(1)
        XCTAssertTrue(alternate.showsPreview)
        table.selectRowIndexes(IndexSet(integer: categories[0]), byExtendingSelection: false)
        check(0)
    }

    func testGeneralAppearanceChangesInTheSameWindow() throws {
        _ = NSApplication.shared
        let controller = SettingsWindowController()
        let window = try XCTUnwrap(controller.window)
        let root = try XCTUnwrap(window.contentView)
        window.animationBehavior = .none
        window.orderFront(nil)
        defer { window.close() }
        let row = try XCTUnwrap(descendants(root).compactMap { $0 as? SettingsRow }.first)
        for name in [NSAppearance.Name.aqua, .darkAqua, .aqua] {
            window.appearance = NSAppearance(named: name)
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            root.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let buttons = descendants(root).compactMap { $0 as? NSButton }
            let actions = ["applyLanguage", "openControl", "openRecording", "resetState", "showRemoval"]
            let toggle = try XCTUnwrap(descendants(root).compactMap { $0 as? NSSwitch }.first)
            let edge = toggle.convert(toggle.bounds, to: root).maxX
            for action in actions {
                let button = try XCTUnwrap(buttons.first { $0.action == NSSelectorFromString(action) })
                XCTAssertEqual(button.convert(button.bounds, to: root).maxX, edge, accuracy: 2, action)
            }
            let bitmap = try XCTUnwrap(row.bitmapImageRepForCachingDisplay(in: row.bounds))
            row.cacheDisplay(in: row.bounds, to: bitmap)
            let color = try XCTUnwrap(bitmap.colorAt(x: 14, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            XCTAssertEqual(color.brightnessComponent < 0.5, name == .darkAqua)
            if let folder = ProcessInfo.processInfo.environment["TABORA_UI_SNAPSHOT_DIR"] {
                let image = NSBitmapImageRep(cgImage: try observedImage(CGWindowID(window.windowNumber)))
                let png = try XCTUnwrap(image.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("general-\(name.rawValue).png"))
            }
        }
    }

    private func exportReview(_ view: NSView, _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["TABORA_GUIDE_REVIEW"] else { return }
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }

    func testOperationsGuideNavigationAndAppearance() throws {
        _ = NSApplication.shared
        let original = L10n.language
        defer { L10n.language = original }
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews + view.subviews.flatMap(descendants)
        }
        for language in AppLanguage.allCases {
            L10n.language = language
            let controller = SettingsWindowController()
            let window = try XCTUnwrap(controller.window)
            defer { window.close() }
            window.animationBehavior = .none
            let root = try XCTUnwrap(window.contentView)
            controller.show(destination: .page(.guide))
            for name in [NSAppearance.Name.aqua, .darkAqua] {
                window.appearance = NSAppearance(named: name)
                var fixedY: CGFloat?
                for topic in GuideTopic.allCases {
                    controller.navigate(to: .topic(topic))
                    RunLoop.main.run(until: Date().addingTimeInterval(0.035))
                    root.layoutSubtreeIfNeeded()
                    let views = descendants(root)
                    let hosts = views.compactMap { $0 as? NSHostingView<OperationPreview> }
                    XCTAssertEqual(hosts.count, 1)
                    let host = try XCTUnwrap(hosts.first)
                    XCTAssertEqual(host.rootView.title, topic.title)
                    XCTAssertNil(host.enclosingScrollView)
                    let frame = host.convert(host.bounds, to: root)
                    if let fixedY { XCTAssertEqual(frame.midY, fixedY, accuracy: 1) }
                    fixedY = frame.midY
                    XCTAssertEqual(frame.height, 140, accuracy: 1)
                    let rows = views.compactMap { $0 as? SettingsRow }
                    let section = try XCTUnwrap(GuideSection.allCases.first { $0.topics.contains(topic) })
                    XCTAssertEqual(rows.count, section.topics.count)
                    XCTAssertEqual(rows.filter(\.showsPreview).count, 1)
                    let selected = try XCTUnwrap(rows.first { $0.showsPreview })
                    let groups = views.compactMap { $0 as? GuideSectionStack }
                    XCTAssertEqual(groups.count, 1)
                    XCTAssertTrue(rows.allSatisfy { $0.layer?.cornerRadius == 0 })
                    let bar = try XCTUnwrap(views.compactMap { $0 as? NSSegmentedControl }.first)
                    XCTAssertFalse(bar.isHidden)
                    XCTAssertNil(bar.enclosingScrollView)
                    XCTAssertEqual(bar.segmentCount, GuideSection.allCases.count)
                    XCTAssertEqual((0..<bar.segmentCount).compactMap { bar.label(forSegment: $0) },
                                   GuideSection.allCases.map(\.title))
                    XCTAssertEqual(bar.label(forSegment: bar.selectedSegment), section.title)
                    XCTAssertGreaterThanOrEqual(bar.frame.width + 1, bar.intrinsicContentSize.width)
                    let barFrame = bar.convert(bar.bounds, to: root)
                    XCTAssertLessThanOrEqual(barFrame.maxY, frame.minY)
                    XCTAssertTrue(views.compactMap { $0 as? NSTextField }.contains { $0.stringValue == topic.title })
                    let clip = try XCTUnwrap(selected.enclosingScrollView?.contentView)
                    func assertInViewport(_ view: NSView, line: UInt = #line) {
                        let rect = view.convert(view.bounds, to: clip)
                        XCTAssertTrue(clip.bounds.insetBy(dx: -1, dy: -1).contains(rect),
                                      "\(language) \(topic) \(rect) \(clip.bounds)", line: line)
                    }
                    assertInViewport(selected)
                    for button in views.compactMap({ $0 as? GuideButton }) {
                        XCTAssertGreaterThanOrEqual(button.bounds.width+1, button.intrinsicContentSize.width)
                        XCTAssertLessThanOrEqual(button.convert(button.bounds, to: root).maxX, root.bounds.maxX-15)
                    }
                    if section == .choices {
                        for row in rows { assertInViewport(row) }
                    }
                    if [.menu, .tabSlots, .undo].contains(topic) {
                        try exportReview(root, language.rawValue + "-" + name.rawValue + "-" + topic.rawValue)
                    }
                }
                let bar = try XCTUnwrap(descendants(root).compactMap { $0 as? NSSegmentedControl }.first)
                for (i, section) in GuideSection.allCases.enumerated() {
                    bar.selectedSegment = i
                    XCTAssertTrue(bar.sendAction(try XCTUnwrap(bar.action), to: bar.target))
                    RunLoop.main.run(until: Date().addingTimeInterval(0.04))
                    let views = descendants(root)
                    let host = try XCTUnwrap(views.compactMap { $0 as? NSHostingView<OperationPreview> }.first)
                    XCTAssertEqual(host.rootView.title, section.topics.first?.title)
                    let rows = views.compactMap { $0 as? SettingsRow }
                    XCTAssertEqual(rows.compactMap { ($0.arrangedSubviews.first as? GuideButton)?.title },
                                   section.topics.map(\.title))
                    let clip = try XCTUnwrap(rows.first?.enclosingScrollView?.contentView)
                    XCTAssertEqual(clip.bounds.minY, 0, accuracy: 1)
                    if section == .choices {
                        let link = try XCTUnwrap(views.compactMap { $0 as? GuideButton }.first {
                            $0.title == SettingsDestination.assist.label + "  ›"
                        })
                        link.performClick(nil)
                        XCTAssertTrue(bar.isHidden)
                        let back = try XCTUnwrap(descendants(root).compactMap { $0 as? NSButton }.first {
                            $0.action == NSSelectorFromString("returnToGuide")
                        })
                        back.performClick(nil)
                        RunLoop.main.run(until: Date().addingTimeInterval(0.04))
                        XCTAssertFalse(bar.isHidden)
                        XCTAssertEqual(bar.selectedSegment, i)
                        let restored = try XCTUnwrap(descendants(root).compactMap { $0 as? NSHostingView<OperationPreview> }.first)
                        XCTAssertEqual(restored.rootView.title, GuideTopic.option.title)
                    }
                }
                let undo = try XCTUnwrap(descendants(root).compactMap { $0 as? GuideButton }.first {
                    $0.title == GuideTopic.undo.title
                })
                undo.performClick(nil)
                let link = try XCTUnwrap(descendants(root).compactMap { $0 as? GuideButton }.first {
                    $0.title == SettingsDestination.command(.restoreLast).label + "  ›"
                })
                link.performClick(nil)
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                let button = try XCTUnwrap(descendants(root).compactMap { $0 as? NSButton }.first {
                    $0.identifier?.rawValue == ShortcutAction.restoreLast.rawValue
                })
                XCTAssertGreaterThan(button.visibleRect.height, 5)
                let back = try XCTUnwrap(descendants(root).compactMap { $0 as? NSButton }.first {
                    $0.action == NSSelectorFromString("returnToGuide")
                })
                XCTAssertFalse(back.isHidden)
                XCTAssertTrue(bar.isHidden)
                back.performClick(nil)
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                let restored = try XCTUnwrap(descendants(root).compactMap { $0 as? NSHostingView<OperationPreview> }.first)
                XCTAssertEqual(restored.rootView.title, GuideTopic.undo.title)
                XCTAssertEqual(bar.label(forSegment: bar.selectedSegment), GuideSection.recovery.title)
                XCTAssertTrue(back.isHidden)
            }
        }
    }

    func testSettingsDescriptionsFitInEveryLanguageAndCategory() throws {
        _ = NSApplication.shared
        let original = L10n.language
        defer { L10n.language = original }
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews + view.subviews.flatMap(descendants)
        }
        for language in AppLanguage.allCases {
            L10n.language = language
            let controller = SettingsWindowController()
            let window = try XCTUnwrap(controller.window)
            defer { window.close() }
            let root = try XCTUnwrap(window.contentView)
            let categories = try XCTUnwrap(descendants(root).compactMap { $0 as? NSTableView }.first)
            for index in 0..<categories.numberOfRows where categories.delegate?.tableView?(categories, shouldSelectRow: index) == true {
                categories.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
                root.layoutSubtreeIfNeeded()
                let scroll = try XCTUnwrap(descendants(root).compactMap { $0 as? NSScrollView }.first { $0.documentView !== categories })
                let document = try XCTUnwrap(scroll.documentView)
                let page = try XCTUnwrap(document.subviews.first)
                let contentEnd = page.convert(page.bounds, to: document).maxY
                let expectedRange = max(0, contentEnd + 16 - scroll.contentView.bounds.height)
                var proposed = scroll.contentView.bounds
                proposed.origin.y = document.bounds.height
                XCTAssertEqual(scroll.contentView.constrainBoundsRect(proposed).minY, expectedRange, accuracy: 1)
                for field in descendants(document).compactMap({ $0 as? NSTextField })
                    where !field.isHiddenOrHasHiddenAncestor && !field.stringValue.isEmpty {
                    let frame = field.convert(field.bounds, to: document)
                    let info = "\(language) tab \(index): \(field.stringValue)"
                    XCTAssertLessThanOrEqual(frame.maxX, scroll.contentSize.width + 1, info)
                    XCTAssertGreaterThanOrEqual(frame.minX, -1, info)
                    if field.maximumNumberOfLines == 1 || field.cell?.wraps == false {
                        XCTAssertLessThanOrEqual(field.intrinsicContentSize.width, frame.width + 1, info)
                    }
                    if let cell = field.cell, cell.wraps {
                        let needed = cell.cellSize(forBounds: CGRect(x: 0, y: 0, width: frame.width, height: 10000))
                        XCTAssertGreaterThanOrEqual(frame.height + 1, needed.height, info)
                    }
                }
            }
        }
    }

    func testSplitLockNoticeDoesNotTakeFocusAndDismisses() throws {
        let screen = try XCTUnwrap(NSScreen.main)
        let notice = SplitLockNotice()
        defer { notice.orderOut(nil) }
        let previousKey = NSApp.keyWindow
        notice.show(enabled: true, on: screen)
        notice.show(enabled: false, on: screen)
        XCTAssertTrue(notice.isVisible)
        XCTAssertTrue(notice.ignoresMouseEvents)
        XCTAssertFalse(notice.canBecomeKey)
        XCTAssertFalse(notice.canBecomeMain)
        XCTAssertTrue(NSApp.keyWindow === previousKey)
        XCTAssertEqual(notice.frame.maxY, screen.visibleFrame.maxY - 10, accuracy: 1)
        let deadline = Date().addingTimeInterval(3)
        while notice.isVisible && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertFalse(notice.isVisible)
    }

    func testPhysicalLivenessDistinguishesMinimizedClosedAndWrongOwner() throws {
        guard AXIsProcessTrusted() else { throw XCTSkip("Accessibility required") }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 320, height: 240),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        defer { window.close() }
        window.orderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let id = CGWindowID(window.windowNumber)
        let service = AXWindowService()
        var value: CFTypeRef?
        XCTAssertEqual(AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()),
            kAXWindowsAttribute as CFString, &value), .success)
        let element = try XCTUnwrap((value as? [AXUIElement])?.first { RuntimeWindowIDResolver().resolve($0) == id })
        XCTAssertEqual(service.physicalWindowLiveness(element: element, pid: getpid(), windowID: id), .alive)
        XCTAssertEqual(service.physicalWindowLiveness(element: element, pid: getpid() + 1, windowID: id), .missing)
        window.miniaturize(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(service.physicalWindowLiveness(element: element, pid: getpid(), windowID: id), .alive)
        window.close()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(service.physicalWindowLiveness(element: element, pid: getpid(), windowID: id), .missing)
    }

    func testPhysicalRetirementAcrossLayoutsWithoutAXDestructionNotification() throws {
        let layouts: [[SnapZone]] = [
            [.leftHalf, .rightHalf],
            [.leftHalf, .topRight, .bottomRight],
            [.topLeft, .topRight, .bottomLeft, .bottomRight]
        ]
        for zones in layouts {
            for closedIndex in zones.indices {
                let controller = SnapController()
                controller.isControllerRunning = true
                controller.isReconcilingPlacementMutation = true
                defer { controller.stop() }
                let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
                let members = zones.indices.map { "fixture-\(zones.count)-\($0)" }
                let group = try XCTUnwrap(controller.explicitGroupStore.reconcileAfterLayoutMutation(
                    preferredMemberID: members[0], displayID: CGMainDisplayID(),
                    placements: zones.indices.map {
                        SplitPlacementGeometry(stableIdentity: members[$0], zone: zones[$0], frame: zones[$0].frame(in: bounds))
                    }, detachedConnections: []))
                controller.lockedPlacements = Dictionary(uniqueKeysWithValues: zones.indices.map {
                    (members[$0], LockedPlacement(element: AXUIElementCreateApplication(getpid()), pid: getpid(),
                        stableIdentity: members[$0], cgWindowID: CGWindowID(100 + $0), zone: zones[$0],
                        displayID: CGMainDisplayID(), appliedFrame: zones[$0].frame(in: bounds)))
                })
                // An unavailable all-Space query must preserve structural truth.
                controller.reconcileMissingExplicitGroupWindows(windowServerSnapshot: [], exactLiveness: { _, _ in .unknown })
                XCTAssertEqual(controller.explicitGroupStore.groups.map(\.id), [group.id])
                // Hidden/minimized/off-Space exact windows still exist.
                controller.reconcileMissingExplicitGroupWindows(windowServerSnapshot: [], exactLiveness: { _, _ in .alive })
                XCTAssertEqual(controller.lockedPlacements.count, zones.count)
                // No AX callback, even while a transform-preservation gate is set.
                controller.isPreservingGroupPresentationForWindowServerTransform = true
                controller.reconcileMissingExplicitGroupWindows(windowServerSnapshot: [], exactLiveness: { pid, id in
                    XCTAssertEqual(pid, getpid())
                    return id == CGWindowID(100 + closedIndex) ? .missing : .alive
                })
                XCTAssertTrue(controller.explicitGroupStore.groups.isEmpty)
                XCTAssertTrue(controller.lockedPlacements.isEmpty)
            }
        }
    }

    func testExactWindowDescriptionUsesRealWindowServerIdentity() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 640, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.orderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        defer { window.close() }
        let id = CGWindowID(window.windowNumber)
        let service = AXWindowService()
        let frame = try XCTUnwrap(service.windowServerFrame(pid: getpid(), windowID: id))
        XCTAssertEqual(frame.width, window.frame.width, accuracy: 1)
        XCTAssertEqual(frame.height, window.frame.height, accuracy: 1)
        XCTAssertNil(service.windowServerFrame(pid: getpid() + 1, windowID: id))
    }

    func testManagedWindowDestroyedNotification() throws {
        guard AXIsProcessTrusted() else {
            throw XCTSkip("The test host has no Accessibility authorization; live AX close notifications require permission.")
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 640, height: 400),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.orderFront(nil)
        defer { window.close() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        var value: CFTypeRef?
        XCTAssertEqual(AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()),
            kAXWindowsAttribute as CFString, &value), .success)
        let elements = try XCTUnwrap(value as? [AXUIElement])
        let element = try XCTUnwrap(elements.first {
            RuntimeWindowIDResolver().resolve($0) == CGWindowID(window.windowNumber)
        })
        let observer = ActiveWindowObserver()
        defer { observer.stop() }
        let delivered = expectation(description: "destroy notification")
        observer.onDestroyed = { target in
            XCTAssertEqual(target.identity, "owned-fixture")
            observer.stop()
            delivered.fulfill()
        }
        observer.synchronizeManagedWindows([.init(identity: "owned-fixture", pid: getpid(), element: element)])
        window.close()
        wait(for: [delivered], timeout: 0.5)
    }

    /// Runs the production group/proxy/destruction path with real native windows.
    /// Does not start the controller's global input monitors or recovery timer.
    func testSplitWindowCloseRetiresVisibleProxyAndPeerLocks() throws {
        try assertSplitWindowClose(zones: [.leftHalf, .rightHalf], closedIndex: 0, deliversNotification: true)
    }

    func testSplitCloseWithStaleAXCensusAndNoNotificationAcrossAllLayouts() throws {
        let layouts: [[SnapZone]] = [
            [.leftHalf, .rightHalf], [.leftHalf, .topRight, .bottomRight],
            [.topLeft, .topRight, .bottomLeft, .bottomRight]
        ]
        for zones in layouts {
            for index in zones.indices {
                try assertSplitWindowClose(zones: zones, closedIndex: index, deliversNotification: false)
            }
        }
    }

    func testMinimizedMemberRemovesPixelsButPreservesGroupAcrossAllLayouts() throws {
        for zones: [SnapZone] in [
            [.leftHalf, .rightHalf], [.leftHalf, .topRight, .bottomRight],
            [.topLeft, .topRight, .bottomLeft, .bottomRight]
        ] {
            try assertSplitWindowClose(zones: zones, closedIndex: zones.count - 1,
                                       deliversNotification: false, minimizesMember: true)
        }
    }

    func testRevokingDisplayedGroupPixelsPreservesProxyAndPlacement() throws {
        try assertSplitWindowClose(zones: [.leftHalf, .rightHalf], closedIndex: 1,
                                   deliversNotification: false, verifyRevocation: true)
    }

    func testDesktopRecoveryWithdrawsProxyOrderedAboveItsMembers() throws {
        try assertSplitWindowClose(zones: [.leftHalf, .rightHalf], closedIndex: 0,
                                   deliversNotification: false, unexpectedProxyFocus: true)
    }

    func testSpaceNotificationKeepsValidatedDesktopAndTransformEvidence() throws {
        try assertSplitWindowClose(zones: [.leftHalf, .rightHalf], closedIndex: 0,
                                   deliversNotification: false) { controller, group, managed, proxyID in
            let proxy = controller.missionControlGroupProxyController
            // The ordinary census excludes our test process as an overlay.
            let snapshot = controller.windowService.windowOcclusionSnapshotOnScreen(
                forExactSelections: Set(managed.map {
                    WindowServerSelectionSnapshot(pid: $0.pid, windowID: $0.cgWindowID!)
                }))
            controller.updateGroupWindowServerEvidence(using: managed, windowServerSnapshot: snapshot)
            XCTAssertEqual(controller.verifiedDesktopProxies().retained, [group.id])
            let window = try XCTUnwrap(NSApp.window(withWindowNumber: Int(proxyID)))
            proxy.retireUnownedProxies(preservingGroupIDs: [],
                continuity: .init(behindFullscreen: [group.id]))
            XCTAssertFalse(window.canBecomeKey)
            proxy.retireUnownedProxies(preservingGroupIDs: [],
                continuity: .init(visible: [group.id]))
            XCTAssertFalse(window.canBecomeKey, "Space publication alone must not simulate a click")
            let scaled = managed.enumerated().map { index, window in
                WindowOcclusionSnapshot(windowID: window.cgWindowID!, pid: window.pid,
                    frame: window.frame.applying(.init(scaleX: 0.5, y: 0.5)), zIndex: index, layer: 0)
            }
            for iteration in 0..<12 {
                if iteration.isMultiple(of: 2) {
                    proxy.retireUnownedProxies(preservingGroupIDs: [],
                        continuity: .init(behindFullscreen: [group.id]))
                } else {
                    // This group never left its desktop. Revealing fullscreen
                    // on a different display can still make this window key.
                    XCTAssertTrue(window.canBecomeKey)
                }
                controller.handleActiveSpaceChange()
                XCTAssertFalse(window.canBecomeKey)
                window.delegate?.windowDidBecomeKey?(Notification(
                    name: NSWindow.didBecomeKeyNotification, object: window))
                XCTAssertFalse(proxy.hasPendingSelectionConfirmation)
                // Both generic refresh and a different group's recovery can
                // see the new Space before automatic focus has settled.
                for unrelated in [Set<SnapGroupID>(), [SnapGroupID()]] {
                    controller.refreshResizeHandles(using: managed, windowServerSnapshot: scaled,
                        windowServerSnapshotCompleteness: .complete, recoveringDesktopGroupIDs: unrelated)
                    XCTAssertTrue(controller.isPreservingGroupPresentationForWindowServerTransform)
                    XCTAssertFalse(window.canBecomeKey)
                    window.delegate?.windowDidBecomeKey?(Notification(name: NSWindow.didBecomeKeyNotification,
                                                                     object: window))
                    XCTAssertFalse(proxy.hasPendingSelectionConfirmation)
                }
                controller.refreshResizeHandles(using: managed, windowServerSnapshot: scaled,
                    windowServerSnapshotCompleteness: .complete, recoveringDesktopGroupIDs: [group.id])
                XCTAssertTrue(window.canBecomeKey)
                XCTAssertEqual(proxy.spaceDescriptor(for: group.id)?.windowID, proxyID)
                XCTAssertNil(controller.activeMissionControlProxyActivation)
                XCTAssertFalse(proxy.hasPendingSelectionConfirmation)
            }
            controller.refreshResizeHandles(using: managed, windowServerSnapshot: snapshot,
                                            windowServerSnapshotCompleteness: .complete)
            XCTAssertEqual(controller.explicitGroupStore.group(id: group.id)?.state, .active)
            XCTAssertEqual(proxy.spaceDescriptor(for: group.id)?.windowID, proxyID)
            controller.lastGroupWindowServerEvidenceByIdentity.removeValue(forKey: managed[0].stableIdentity)
            controller.handleActiveSpaceChange()
            XCTAssertFalse(proxy.hasPresentation(for: group.id))
            XCTAssertTrue(controller.lastGroupWindowServerEvidenceByIdentity.isEmpty)
        }
    }

    func testEarlyDesktopRevealClickRequiresCurrentProxyAndAllMembers() throws {
        try assertSplitWindowClose(zones: [.leftHalf, .rightHalf], closedIndex: 0,
                                   deliversNotification: false) { controller, group, managed, proxyID in
            let proxy = controller.missionControlGroupProxyController
            let window = try XCTUnwrap(NSApp.window(withWindowNumber: Int(proxyID)))
            let normal = controller.windowService.windowOcclusionSnapshotOnScreen(
                forExactSelections: Set(managed.map {
                    WindowServerSelectionSnapshot(pid: $0.pid, windowID: $0.cgWindowID!)
                }))
            controller.updateGroupWindowServerEvidence(using: managed, windowServerSnapshot: normal)
            let scale = CGAffineTransform(scaleX: 0.5, y: 0.5)
            let tile = window.frame.applying(scale)
            let center = CGPoint(x: tile.midX, y: tile.midY)
            let members = managed.enumerated().map { i, w in
                WindowOcclusionSnapshot(windowID: w.cgWindowID!, pid: w.pid,
                    frame: w.frame.applying(scale), zIndex: i, layer: 0)
            }
            func surface(_ frame: CGRect, pid: pid_t = getpid()) -> WindowOcclusionSnapshot {
                .init(windowID: proxyID, pid: pid, frame: frame, zIndex: 2, layer: 0)
            }
            let full = members + [surface(tile)]
            func check(_ point: CGPoint, _ snapshot: [WindowOcclusionSnapshot],
                       stale: Bool = false, cancel: Bool = false, accepts: Bool = false) {
                controller.handleActiveSpaceChange()
                XCTAssertFalse(window.canBecomeKey)
                if cancel { controller.invalidatePendingOperations() }
                let timestamp = stale ? 0 : ProcessInfo.processInfo.systemUptime
                controller.recheckDesktopRevealClick(at: point, timestamp: timestamp, using: snapshot)
                XCTAssertEqual(window.canBecomeKey, accepts)
                XCTAssertFalse(proxy.hasPendingSelectionConfirmation)
                XCTAssertNil(controller.activeMissionControlProxyActivation)
            }
            check(center, full, stale: true)
            check(center, full, cancel: true)
            check(CGPoint(x: tile.maxX + 5, y: tile.midY), full)
            check(center, members)
            check(center, members + [surface(tile, pid: getpid() + 1)])
            check(center, members + [surface(window.frame)])
            check(center, [members[0], surface(tile)])
            check(center, normal + [surface(tile)])
            // The ordinary transform detector also accepts enlargement.
            // A fast click is only evidence for a scaled-down thumbnail.
            let enlarged = managed.enumerated().map { i, w in
                WindowOcclusionSnapshot(windowID: w.cgWindowID!, pid: w.pid,
                    frame: w.frame.applying(.init(scaleX: 1.2, y: 1.2)), zIndex: i, layer: 0)
            }
            check(center, enlarged + [surface(tile)])
            var stretched = tile
            stretched.size.height = window.frame.height
            check(center, members + [surface(stretched)])
            check(center, full, accepts: true)
        }
    }

    func testSpaceVerificationCancelsEarlierMissingWindowSample() throws {
        try assertSplitWindowClose(zones: [.leftHalf, .rightHalf], closedIndex: 0,
                                   deliversNotification: false) { controller, group, windows, proxyID in
            let normal = controller.windowService.windowOcclusionSnapshotOnScreen(
                forExactSelections: Set(windows.map {
                    WindowServerSelectionSnapshot(pid: $0.pid, windowID: $0.cgWindowID!)
                }))
            controller.updateGroupWindowServerEvidence(using: windows, windowServerSnapshot: normal)
            controller.explicitGroupStore.suspendForSpaceTransition()
            let id = try XCTUnwrap(windows.first?.cgWindowID)
            controller.reconcileMissingExplicitGroupWindows(windowServerSnapshot: [],
                exactLiveness: { _, candidate in candidate == id ? .missing : .alive })
            XCTAssertEqual(controller.pendingFullscreenClosureChecks.count, 1)
            // The Space notification resolves the exact physical windows before
            // the next ordinary census. A later miss must start a new check.
            controller.handleActiveSpaceChange()
            XCTAssertEqual(controller.missionControlGroupProxyController
                .validatedDesktopProxy(for: group)?.windowID, proxyID)
            XCTAssertTrue(controller.pendingFullscreenClosureChecks.isEmpty)
            RunLoop.main.run(until: Date().addingTimeInterval(0.12))
            XCTAssertEqual(controller.explicitGroupStore.group(id: group.id)?.memberIDs, group.memberIDs)
        }
    }

    func testFullscreenRevealRechecksTransientPhysicalLossAndStillRetiresClosedGroup() throws {
        try assertSplitWindowClose(zones: [.leftHalf, .rightHalf], closedIndex: 0,
                                   deliversNotification: false) { controller, group, windows, proxyID in
            let proxy = controller.missionControlGroupProxyController
            let id = try XCTUnwrap(windows.first?.cgWindowID)
            controller.explicitGroupStore.suspendForSpaceTransition()
            proxy.retireUnownedProxies(preservingGroupIDs: [],
                continuity: .init(behindFullscreen: [group.id]))
            func observe(_ result: WindowLiveness) {
                controller.reconcileMissingExplicitGroupWindows(windowServerSnapshot: [],
                    exactLiveness: { _, candidate in candidate == id ? result : .alive })
            }

            // A later positive sample must cancel a pending negative one.
            observe(.missing)
            observe(.missing)
            XCTAssertEqual(controller.pendingFullscreenClosureChecks.count, 1)
            observe(.alive)
            XCTAssertTrue(controller.pendingFullscreenClosureChecks.isEmpty)
            RunLoop.main.run(until: Date().addingTimeInterval(0.12))
            XCTAssertEqual(proxy.validatedDesktopProxy(for: group)?.windowID, proxyID)

            for recovered in [WindowLiveness.alive, .unknown] {
                var reads = 0
                controller.reconcileMissingExplicitGroupWindows(windowServerSnapshot: [],
                    exactLiveness: { _, candidate in
                        guard candidate == id else { return .alive }
                        reads += 1
                        return reads == 1 ? .missing : recovered
                    })
                RunLoop.main.run(until: Date().addingTimeInterval(0.12))
                XCTAssertEqual(reads, 2)
                XCTAssertEqual(controller.explicitGroupStore.group(id: group.id)?.memberIDs, group.memberIDs)
                XCTAssertEqual(proxy.validatedDesktopProxy(for: group)?.windowID, proxyID)
            }
            observe(.missing)
            XCTAssertTrue(proxy.hasPresentation(for: group.id))
            RunLoop.main.run(until: Date().addingTimeInterval(0.12))
            XCTAssertNil(controller.explicitGroupStore.group(id: group.id))
            XCTAssertFalse(proxy.hasPresentation(for: group.id))
            XCTAssertTrue(controller.lockedPlacements.isEmpty)
        }
    }

    func testSelectionOnAnotherDisplayKeepsOnlyValidatedFullscreenPeerInert() throws {
        try assertSplitWindowClose(zones: [.leftHalf, .rightHalf], closedIndex: 0,
                                   deliversNotification: false) { controller, group, _, proxyID in
            let proxy = controller.missionControlGroupProxyController
            let window = try XCTUnwrap(NSApp.window(withWindowNumber: Int(proxyID)))
            proxy.retireUnownedProxies(preservingGroupIDs: [],
                continuity: .init(behindFullscreen: [group.id]))
            proxy.retireUnownedProxies(preservingGroupIDs: [],
                continuity: .init(visible: [group.id]))
            proxy.noteMissionControlTransitionObserved(groupID: group.id, desktopRevealConfirmed: true)
            XCTAssertTrue(window.canBecomeKey)
            proxy.cancelUnselectedTransitions(except: SnapGroupID())
            XCTAssertEqual(proxy.validatedDesktopProxy(for: group)?.windowID, proxyID)
            XCTAssertFalse(window.canBecomeKey)
            window.delegate?.windowDidBecomeKey?(Notification(
                name: NSWindow.didBecomeKeyNotification, object: window))
            XCTAssertFalse(proxy.hasPendingSelectionConfirmation)
            XCTAssertNil(controller.activeMissionControlProxyActivation)
            proxy.retireUnownedProxies(preservingGroupIDs: [], continuity: .init())
            XCTAssertFalse(proxy.hasPresentation(for: group.id))
        }
    }

    func testTransientResultRechecksTransformBeforeReplacingNormalPixels() throws {
        try assertSplitWindowClose(zones: [.leftHalf, .rightHalf], closedIndex: 0,
                                   deliversNotification: false) { controller, group, managed, proxyID in
            let proxy = controller.missionControlGroupProxyController
            let view = try XCTUnwrap(NSApp.window(withWindowNumber: Int(proxyID))?.contentView)
            func assertReplacement(_ expected: Bool) throws {
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                // Display color conversion can give a solid green test image
                // a nonzero red channel. Distinguish it from both original
                // panels (blue and orange) by hue, and verify each separately.
                for x in [bitmap.pixelsWide / 4, 3 * bitmap.pixelsWide / 4] {
                    let color = try XCTUnwrap(bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)?
                        .usingColorSpace(.sRGB))
                    XCTAssertGreaterThan(color.alphaComponent, 0.9)
                    let green = color.greenComponent
                    XCTAssertEqual(green > 0.8 && green - max(color.redComponent, color.blueComponent) > 0.3,
                                   expected, "Unexpected preview at x = \(x)")
                    if !expected {
                        let blueMinusRed = color.blueComponent - color.redComponent
                        XCTAssertGreaterThan(x < bitmap.pixelsWide / 2 ? blueMinusRed : -blueMinusRed, 0.3)
                    }
                }
            }
            let rect = managed[0].frame
            let context = try XCTUnwrap(CGContext(data: nil, width: Int(rect.width), height: Int(rect.height),
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
            context.fill(CGRect(origin: .zero, size: rect.size))
            let fresh = try XCTUnwrap(context.makeImage())
            let scaled = managed.enumerated().map { index, window in
                WindowOcclusionSnapshot(windowID: window.cgWindowID!, pid: window.pid,
                    frame: window.frame.applying(.init(scaleX: 0.5, y: 0.5)), zIndex: index, layer: 0)
            }
            proxy.update(groups: [group], visibleWindowsByIdentity: Dictionary(uniqueKeysWithValues:
                managed.map { ($0.stableIdentity, $0) }), displayOrdinalsByGroupID: [group.id: 1],
                structuralGroupIDs: [group.id], structuralMemberIDs: group.memberIDs,
                structuralMemberIDsByGroupID: [group.id: group.memberIDs],
                previewVisibilityEvaluationByGroupID: [group.id: .hot], previewsEnabled: true,
                transientPreviewsEnabled: true, previewCacheByteLimit: 16 * 1024 * 1024,
                previewProvider: { _, _ in nil }, transientPreviewProvider: { _, _ in fresh })
            proxy.setDesktopPresentationStable(false)
            for stillOpen in [false, true] {
                let checked = self.expectation(description: "Revalidated before drawing")
                proxy.currentTransitionAuthorization = { id in
                    XCTAssertEqual(id, group.id)
                    checked.fulfill()
                    return stillOpen
                }
                proxy.beginTransientPreviewSession(targetGroupIDs: [group.id])
                proxy.noteTransientMissionControlTransformObservation(windowServerSnapshot: scaled, now: 1)
                proxy.noteTransientMissionControlTransformObservation(windowServerSnapshot: scaled, now: 1.1)
                self.wait(for: [checked], timeout: 2)
                try assertReplacement(stillOpen)
                proxy.endTransientPreviewSession()
                try assertReplacement(false)
            }
        }
    }

    private func assertSplitWindowClose(zones: [SnapZone], closedIndex: Int,
                                       deliversNotification: Bool, minimizesMember: Bool = false,
                                       verifyRevocation: Bool = false, unexpectedProxyFocus: Bool = false,
                                       exerciseProxy: ((SnapController, SnapGroup, [ManagedWindow], CGWindowID) throws -> Void)? = nil) throws {
        guard AXIsProcessTrusted() else { throw XCTSkip("Accessibility required") }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let controller = SnapController()
        controller.isControllerRunning = true
        controller.isReconcilingPlacementMutation = true
        let visible = try XCTUnwrap(NSScreen.screens.first).visibleFrame.insetBy(dx: 24, dy: 24)
        let bounds = CGRect(x: ceil(visible.minX), y: ceil(visible.minY),
                            width: 2 * floor(min(720, visible.width) / 2),
                            height: 2 * floor(min(560, visible.height) / 2))
        let windows = zones.indices.map { index -> NSWindow in
            let window = NSWindow(contentRect: zones[index].frame(in: bounds),
                                  styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none
            window.tabbingMode = .disallowed
            window.setFrame(zones[index].frame(in: bounds), display: false)
            window.title = "Tabora owned split fixture \(index)"
            window.backgroundColor = index == 0 ? .systemBlue : .systemOrange
            window.orderFront(nil)
            return window
        }
        defer { controller.stop(); windows.forEach { $0.close() } }
        // WindowServer may temporarily report compositor-scaled bounds for our
        // windows. Establish the physical fixture before exercising closure.
        let service = controller.windowService
        let expected = zones.map { $0.frame(in: bounds) }
        let layoutDeadline = Date().addingTimeInterval(2)
        var observed: [CGRect?]
        repeat {
            observed = windows.map { service.windowServerFrame(pid: getpid(), windowID: CGWindowID($0.windowNumber)) }
            if zip(observed, expected).allSatisfy({ $0 == $1 }) { break }
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        } while Date() < layoutDeadline
        guard zip(observed, expected).allSatisfy({ $0 == $1 }) else {
            return XCTFail("Before closure: expected fixture frames \(expected), observed \(observed)")
        }
        var raw: CFTypeRef?
        XCTAssertEqual(AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()),
            kAXWindowsAttribute as CFString, &raw), .success)
        let elements = try XCTUnwrap(raw as? [AXUIElement])
        let managed = try windows.map { window -> ManagedWindow in
            let id = CGWindowID(window.windowNumber)
            let element = try XCTUnwrap(elements.first { RuntimeWindowIDResolver().resolve($0) == id })
            let frame = try XCTUnwrap(AXWindowService().windowServerFrame(pid: getpid(), windowID: id))
            return ManagedWindow(element: element, pid: getpid(), title: window.title, appIcon: NSImage(systemSymbolName: "app", accessibilityDescription: nil),
                frame: frame, isMinimized: false, isFullscreen: false, cgWindowID: id)
        }
        let placements = zip(managed, zones).map { window, zone in
            SplitPlacementGeometry(stableIdentity: window.stableIdentity, zone: zone, frame: window.frame)
        }
        let group = try XCTUnwrap(controller.explicitGroupStore.reconcileAfterLayoutMutation(
            preferredMemberID: managed[0].stableIdentity, displayID: CGMainDisplayID(),
            placements: placements, detachedConnections: []), "Fixture frames: \(managed.map(\.frame)) zones: \(zones)")
        controller.lockedPlacements = Dictionary(uniqueKeysWithValues: zip(managed, zones).map { window, zone in
            (window.stableIdentity, LockedPlacement(element: window.element, pid: window.pid,
                stableIdentity: window.stableIdentity, cgWindowID: window.cgWindowID, zone: zone,
                displayID: CGMainDisplayID(), appliedFrame: window.frame))
        })
        let proxy = controller.missionControlGroupProxyController
        // This fixture supplies its own scoped census; never enumerate or mutate
        // other apps through the controller's normal presentation callbacks.
        proxy.onPreviewCacheReady = nil
        proxy.onPreviewConfirmationNeeded = nil
        func refresh() {
            proxy.update(groups: [group], visibleWindowsByIdentity: Dictionary(uniqueKeysWithValues:
                managed.map { ($0.stableIdentity, $0) }), displayOrdinalsByGroupID: [group.id: 1],
                structuralGroupIDs: [group.id], structuralMemberIDs: group.memberIDs,
                structuralMemberIDsByGroupID: [group.id: group.memberIDs],
                previewVisibilityEvaluationByGroupID: [group.id: .hot], previewsEnabled: true,
                previewCacheByteLimit: 16 * 1024 * 1024,
                previewProvider: { id, authorized in
                    guard authorized(), let id else { return nil }
                    return WindowPreviewCaptureService.capture(for: id, capacityWait: 0.45, isGroupPreview: true, expectedOwnerPID: getpid(), shouldCapture: authorized)
                }, transientPreviewProvider: { _, _ in nil })
        }
        proxy.onPreviewCacheReady = { refresh() }
        defer { proxy.onPreviewCacheReady = nil }
        refresh()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        refresh()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let descriptor = try XCTUnwrap(proxy.spaceDescriptor(for: group.id))
        let proxyWindow = try XCTUnwrap(app.windows.first { $0.windowNumber > 0 && CGWindowID($0.windowNumber) == descriptor.windowID })
        XCTAssertTrue(proxyWindow.isVisible, "Must start with a real visible proxy, not only a dictionary entry")
        XCTAssertGreaterThan(proxyWindow.alphaValue, 0)
        if unexpectedProxyFocus {
            proxy.onPreviewCacheReady = nil
            proxy.currentTransitionAuthorization = { _ in false }
            proxyWindow.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            let observation = controller.windowService.windowOcclusionSnapshotObservation(includingOrder: true)
            proxy.withdrawUnsafeDesktopProxies(orderedWindowIDs: observation.orderedWindowIDs)
            XCTAssertFalse(proxyWindow.isVisible)
            XCTAssertTrue(proxyWindow.ignoresMouseEvents)
            XCTAssertEqual(controller.explicitGroupStore.groups.map(\.id), [group.id])
            return
        }
        proxyWindow.displayIfNeeded()
        let readyDeadline = Date().addingTimeInterval(3)
        var bitmap: NSBitmapImageRep
        var leftColor: NSColor
        var rightColor: NSColor
        repeat {
            bitmap = NSBitmapImageRep(cgImage: try observedImage(descriptor.windowID))
            leftColor = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 4,
            y: bitmap.pixelsHigh / 4)?.usingColorSpace(.deviceRGB))
            rightColor = try XCTUnwrap(bitmap.colorAt(x: 3 * bitmap.pixelsWide / 4,
            y: bitmap.pixelsHigh / 4)?.usingColorSpace(.deviceRGB))
            if abs(leftColor.redComponent - rightColor.redComponent) > 0.3 { break }
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        } while Date() < readyDeadline
        // The fixture census is valid only until closure. Stop replaying it
        // before handing lifecycle ownership back to the controller.
        proxy.onPreviewCacheReady = nil
        XCTAssertGreaterThan(abs(leftColor.redComponent - rightColor.redComponent), 0.3,
            "The proxy must contain both captured window images, not an empty placeholder")
        if let exerciseProxy {
            try exerciseProxy(controller, group, managed, descriptor.windowID)
            return
        }
        if verifyRevocation {
            proxy.setPreviewsEnabled(false)
            proxyWindow.displayIfNeeded()
            let cleared = NSBitmapImageRep(cgImage: try observedImage(descriptor.windowID))
            let a = try XCTUnwrap(cleared.colorAt(x: cleared.pixelsWide / 4,
                y: cleared.pixelsHigh / 4)?.usingColorSpace(.deviceRGB))
            let b = try XCTUnwrap(cleared.colorAt(x: 3 * cleared.pixelsWide / 4,
                y: cleared.pixelsHigh / 4)?.usingColorSpace(.deviceRGB))
            XCTAssertLessThan(abs(a.redComponent - b.redComponent), 0.05)
            XCTAssertGreaterThan(max(abs(a.redComponent - leftColor.redComponent),
                                     abs(b.redComponent - rightColor.redComponent)), 0.15)
            XCTAssertTrue(proxyWindow.isVisible)
            XCTAssertEqual(controller.explicitGroupStore.groups.map(\.id), [group.id])
            XCTAssertEqual(controller.lockedPlacements.count, zones.count)
            return
        }
        if let folder = ProcessInfo.processInfo.environment["TABORA_UI_SNAPSHOT_DIR"],
           let png = bitmap.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("split-proxy-before-close.png"))
        }
        if !deliversNotification { controller.activeWindowObserver.stop() }
        let start = ProcessInfo.processInfo.systemUptime
        if minimizesMember { windows[closedIndex].miniaturize(nil) }
        else { windows[closedIndex].performClose(nil) }
        if !deliversNotification {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            // Deliberately supply the stale pre-close AX census. The shared
            // physical-lifetime gate must run before geometry/preservation.
            let snapshot = managed.indices.filter { $0 != closedIndex }.map {
                WindowOcclusionSnapshot(windowID: managed[$0].cgWindowID!, pid: getpid(),
                    frame: managed[$0].frame, zIndex: $0, layer: 0)
            }
            let census = minimizesMember ? managed.enumerated().filter { $0.offset != closedIndex }.map(\.element) : managed
            controller.refreshResizeHandles(using: census, windowServerSnapshot: snapshot,
                                             windowServerSnapshotCompleteness: .complete)
        }
        let deadline = start + 0.5
        while proxy.hasPresentation(for: group.id), ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.001))
        }
        XCTAssertFalse(proxy.hasPresentation(for: group.id))
        XCTAssertFalse(proxyWindow.isVisible)
        if minimizesMember {
            XCTAssertEqual(controller.lockedPlacements.count, zones.count)
            XCTAssertEqual(controller.explicitGroupStore.groups.map(\.id), [group.id])
        } else {
            XCTAssertTrue(controller.lockedPlacements.isEmpty)
            XCTAssertTrue(controller.explicitGroupStore.groups.isEmpty)
        }
        for index in zones.indices where index != closedIndex {
            XCTAssertTrue(windows[index].isVisible)
        }
        // AppKit publishes orderOut to Window Server on the next run-loop turn.
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, descriptor.windowID) as? [[String: Any]]
        XCTAssertFalse(info?.contains { ($0[kCGWindowIsOnscreen as String] as? Bool) == true } ?? false)
        XCTAssertFalse(proxy.hasPresentation(for: group.id), "Late capture/order callbacks must not resurrect a retired proxy")
        XCTAssertFalse(proxyWindow.isVisible)
    }

    func testCanceledPhysicalCaptureCannotOverlapOrPublishIntoNewSession() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 640, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.orderFront(nil)
        defer { window.close() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let context = try XCTUnwrap(CGContext(data: nil, width: 640, height: 432,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 432))
        let pixels = try XCTUnwrap(context.makeImage())
        let plan = MissionControlTransientPreviewGroupPlan(groupID: SnapGroupID(), groupRevision: 1,
            displayID: CGMainDisplayID(), proxyFrame: window.frame,
            members: [.init(stableIdentity: "fixture", pid: getpid(), windowID: CGWindowID(window.windowNumber),
                relativeFrame: CGRect(x: 0, y: 0, width: 640, height: 432),
                targetPixelSize: .init(width: 640, height: 432), byteBudget: 640 * 432 * 4)])
        let capturer = MissionControlTransientPreviewCapturer()
        let entered = expectation(description: "provider entered")
        let finished = expectation(description: "physical capture quiesced")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal(); capturer.cancel() }
        XCTAssertTrue(capturer.capture(generation: 10, plans: [plan], previewProvider: { _, authorized in
            XCTAssertTrue(authorized())
            entered.fulfill()
            _ = release.wait(timeout: .now() + 2)
            XCTAssertFalse(authorized())
            return pixels
        }, onGroupReady: { _ in XCTFail("Canceled pixels were published") }, onFinished: { finished.fulfill() }))
        wait(for: [entered], timeout: 1)
        capturer.cancel()
        XCTAssertFalse(capturer.capture(generation: 11, plans: [plan], previewProvider: { _, _ in
            XCTFail("A second physical capture overlapped"); return pixels
        }, onGroupReady: { _ in XCTFail("Overlapping capture published") }, onFinished: {}))
        release.signal()
        wait(for: [finished], timeout: 1)
        let next = expectation(description: "new session published")
        let ended = expectation(description: "new session completed")
        XCTAssertTrue(capturer.capture(generation: 12, plans: [plan], previewProvider: { _, authorized in
            XCTAssertTrue(authorized()); return pixels
        }, onGroupReady: { result in
            XCTAssertEqual(result.groupID, plan.groupID); next.fulfill()
        }, onFinished: { ended.fulfill() }))
        wait(for: [next, ended], timeout: 1)
    }

    func testInitialSetupNavigatesInOneWindowAndPreservesChoices() throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.finishLaunching()
        let controller = InitialSetupWindowController(language: .japanese)
        let window = try XCTUnwrap(controller.window)
        window.orderFront(nil)
        defer { window.close() }
        let number = window.windowNumber
        func primaryOrigin() throws -> CGPoint {
            let content = try XCTUnwrap(window.contentView)
            content.layoutSubtreeIfNeeded()
            let button = try XCTUnwrap(content.subviews.flatMap(\.subviews).first {
                $0.identifier?.rawValue == "setup.primary"
            })
            return button.convert(CGPoint(x: button.bounds.maxX, y: 0), to: content)
        }
        let firstOrigin = try primaryOrigin()
        XCTAssertEqual(firstOrigin.x, window.contentView!.bounds.width - 28, accuracy: 1)
        controller.perform(NSSelectorFromString("advance"))
        XCTAssertTrue(controller.window === window)
        XCTAssertEqual(window.windowNumber, number)
        let stack = try XCTUnwrap(window.contentView?.subviews.first as? NSStackView)
        let choices = descendants(stack).compactMap { $0 as? NSSwitch }
        XCTAssertEqual(choices.count, 2)
        choices.forEach { $0.state = .on }
        let secondOrigin = try primaryOrigin()
        XCTAssertEqual(firstOrigin.x, secondOrigin.x, accuracy: 1)
        XCTAssertEqual(firstOrigin.y, secondOrigin.y, accuracy: 1)
        controller.perform(NSSelectorFromString("goBack"))
        XCTAssertTrue(controller.window === window)
        controller.perform(NSSelectorFromString("advance"))
        XCTAssertTrue(choices.allSatisfy { $0.state == .on })
        XCTAssertEqual(window.windowNumber, number)
        // Never press Finish: no login-item or screen-recording mutation.
    }

    private func assertPatentNoticeFits(in stack: NSStackView, language: AppLanguage) throws {
        let field = try XCTUnwrap(stack.arrangedSubviews.compactMap { $0 as? NSTextField }.first {
            $0.stringValue == L10n.text("setup.patents", language: language)
        })
        XCTAssertFalse(field.isHiddenOrHasHiddenAncestor)
        let cell = try XCTUnwrap(field.cell)
        let available = NSRect(x: 0, y: 0, width: field.bounds.width, height: .greatestFiniteMagnitude)
        XCTAssertGreaterThanOrEqual(field.bounds.height + 1, cell.cellSize(forBounds: available).height,
                                    "Patent notice clipped in \(language.rawValue)")
    }

    func testAppInformationNoticeLayoutsDoNotApplySettings() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        for language in AppLanguage.allCases {
            for presentation in [InstallationPresentation.informationUpdate, .review] {
                let controller = InitialSetupWindowController(language: language, presentation: presentation)
                let window = try XCTUnwrap(controller.window)
                window.animationBehavior = .none
                window.orderFront(nil)
                defer { window.close() }
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                let content = try XCTUnwrap(window.contentView)
                content.layoutSubtreeIfNeeded()
                let stack = try XCTUnwrap(content.subviews.first as? NSStackView)
                try assertPatentNoticeFits(in: stack, language: language)
                for view in stack.arrangedSubviews {
                    XCTAssertGreaterThan(view.frame.height, 0)
                    XCTAssertLessThanOrEqual(view.frame.maxY, stack.bounds.height + 1)
                }
                if presentation == .informationUpdate,
                   let folder = ProcessInfo.processInfo.environment["TABORA_UI_SNAPSHOT_DIR"],
                   let pixels = try? observedImage(CGWindowID(window.windowNumber)),
                   let png = NSBitmapImageRep(cgImage: pixels).representation(using: .png, properties: [:]) {
                    try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("information-\(language.rawValue).png"))
                }
            }
        }
    }

    @MainActor
    func testGeneralOpensOnlyIndividualGuides() throws {
        _ = NSApplication.shared
        guard SetupGuide.supported(on: ProcessInfo.processInfo.operatingSystemVersion) else {
            throw XCTSkip("Individual guides require macOS 26")
        }
        let controller = SettingsWindowController()
        defer { controller.close() }
        let root = try XCTUnwrap(controller.window?.contentView)
        let buttons = descendants(root).compactMap { $0 as? NSButton }
        XCTAssertFalse(buttons.contains { $0.action == NSSelectorFromString("reopenGuide") })
        var requested: SetupPanel?
        controller.onShowGuide = { requested = $0 }
        for (action, panel) in [("openControl", SetupPanel.control), ("openRecording", .recording), ("desktopGuide", .desktop)] {
            let button = try XCTUnwrap(buttons.first { $0.action == NSSelectorFromString(action) })
            button.performClick(nil)
            XCTAssertEqual(requested, panel)
            let defaults = MemoryInstallationDefaults()
            let guide = SetupGuide(panel: panel, defaults: defaults)
            XCTAssertEqual(guide.stage, panel.stage)
            XCTAssertFalse(guide.firstRun)
            XCTAssertNil(SetupGuideView(guide: guide).previous)
            XCTAssertTrue(guide.installed.isEmpty)
            guide.go(.options)
            guide.completeChoices()
            XCTAssertEqual(guide.stage, panel.stage)
            XCTAssertTrue(defaults.values.isEmpty)
        }
    }

    @MainActor
    func testSetupGuideCompletesOnArrivalAfterRecordingRestart() throws {
        _ = NSApplication.shared
        let defaults = MemoryInstallationDefaults()
        defaults.set(false, forKey: InstallationLifecycle.completionKey)
        SetupProgress(stage: .recording, language: .english, wantsCapture: true, login: false,
                      gestures: false, migration: false, selected: []).save(in: defaults)
        RecordingReturn.guide.save(in: defaults)
        var completions = 0
        func openedGuide() throws -> (SetupGuide, NSWindow) {
            let guide = SetupGuide(defaults: defaults, controlGranted: { true })
            guide.onComplete = { completions += 1 }
            guide.show()
            let window = try XCTUnwrap(NSApp.windows.first { $0.delegate === guide })
            XCTAssertTrue(window.isVisible)
            XCTAssertEqual(guide.stage, .finish)
            XCTAssertTrue(guide.wantsCapture)
            XCTAssertEqual(window.level, .normal)
            return (guide, window)
        }

        let (old, window) = try openedGuide()
        old.prepareForTermination()
        window.close()
        XCTAssertEqual(completions, 0)
        XCTAssertNil(RecordingReturn.pending(in: defaults))
        XCTAssertNil(SetupProgress.load(in: defaults))
        XCTAssertFalse(InstallationLifecycle.needsSetup(domain: "dev.pent.Tabora.community", defaults: defaults))

        // Legacy builds marked completion before requesting capture.
        RecordingReturn.guide.save(in: defaults)
        let (restored, restoredWindow) = try openedGuide()
        restored.finish()
        XCTAssertFalse(restoredWindow.isVisible)
        XCTAssertEqual(completions, 1)
        XCTAssertNil(RecordingReturn.pending(in: defaults))

        RecordingReturn.guide.save(in: defaults)
        let (_, dismissed) = try openedGuide()
        dismissed.performClose(nil)
        XCTAssertEqual(completions, 2)
        XCTAssertNil(RecordingReturn.pending(in: defaults))
        XCTAssertFalse(restored.openOperations)
        RecordingReturn.guide.save(in: defaults)
        let (withGuide, finalWindow) = try openedGuide()
        withGuide.showOperations()
        XCTAssertTrue(withGuide.openOperations)
        XCTAssertFalse(finalWindow.isVisible)
        XCTAssertEqual(completions, 3)
        XCTAssertNil(RecordingReturn.pending(in: defaults))
    }

    @MainActor
    func testDemoTimelineStopsPeriodicUpdates() {
        _ = NSApplication.shared
        var clock = DemoClock()
        var updates = 0
        func demo(reduce: Bool = false) -> DemoTimeline<Color> {
            DemoTimeline(playback: clock, reduce: reduce) { _ in
                updates += 1
                return Color.blue
            }
        }
        clock.setRunning(true, at: Date())
        let host = NSHostingView(rootView: demo())
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 160, height: 100),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = host
        window.center()
        window.orderFront(nil)
        defer { window.close() }
        func periodicUpdates() -> Int {
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            let initial = updates
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            return updates - initial
        }
        XCTAssertGreaterThan(periodicUpdates(), 0)
        clock.setRunning(false, at: Date())
        host.rootView = demo()
        XCTAssertEqual(periodicUpdates(), 0)
        clock.setRunning(true, at: Date())
        host.rootView = demo()
        XCTAssertGreaterThan(periodicUpdates(), 0)
        host.rootView = demo(reduce: true)
        XCTAssertEqual(periodicUpdates(), 0)
    }

    func testSetupDemoExcludesPausedTime() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var clock = DemoClock()
        XCTAssertFalse(clock.running)
        clock.setRunning(true, at: start)
        clock.setRunning(false, at: start.addingTimeInterval(2))
        XCTAssertEqual(clock.elapsed(at: start.addingTimeInterval(600)), 2)
        clock.setRunning(true, at: start.addingTimeInterval(600))
        XCTAssertEqual(clock.elapsed(at: start.addingTimeInterval(601)), 3)
    }

    @MainActor
    func testSetupDemosPauseWhenGuideLosesFocusOrHides() throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        let guide = SetupGuide(defaults: MemoryInstallationDefaults())
        guide.show()
        let window = try XCTUnwrap(NSApp.windows.first { $0.delegate === guide })
        defer { window.close() }
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 160, height: 100),
                             styleMask: .titled, backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        func dispatchEvents() {
            let deadline = Date().addingTimeInterval(0.4)
            while Date() < deadline,
                  let event = NSApp.nextEvent(matching: .any, until: deadline, inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
        }
        dispatchEvents()
        guard NSApp.isActive else { throw XCTSkip("Guide focus needs foreground access") }
        XCTAssertFalse(guide.playback.running)
        guide.go(.options)
        dispatchEvents()
        XCTAssertTrue(guide.playback.running)
        other.makeKeyAndOrderFront(nil)
        dispatchEvents()
        XCTAssertTrue(window.isVisible)
        XCTAssertFalse(guide.playback.running)
        window.makeKeyAndOrderFront(nil)
        dispatchEvents()
        XCTAssertTrue(guide.playback.running)
        window.orderOut(nil)
        dispatchEvents()
        XCTAssertFalse(guide.playback.running)
        guide.show()
        dispatchEvents()
        XCTAssertTrue(guide.playback.running)
        guide.prepareForTermination()
        XCTAssertFalse(guide.playback.running)
    }

    @MainActor
    func testLearnMoreRequiresFinalPageAndOnlyOpensOnce() throws {
        _ = NSApplication.shared
        let defaults = MemoryInstallationDefaults()
        let early = SetupGuide(defaults: defaults, controlGranted: { true })
        early.showOperations()
        XCTAssertFalse(early.openOperations)
        SetupProgress(stage: .finish, language: .japanese, wantsCapture: false, login: false,
                      gestures: false, migration: false, selected: []).save(in: defaults)
        let guide = SetupGuide(defaults: defaults, controlGranted: { true })
        var routes: [Bool] = []
        guide.onComplete = { [weak guide] in routes.append(guide?.openOperations == true) }
        guide.show()
        XCTAssertEqual(guide.stage, .finish)
        XCTAssertFalse(guide.openOperations)
        guide.showOperations()
        XCTAssertEqual(routes, [true])
        XCTAssertNil(SetupProgress.load(in: defaults))
        XCTAssertFalse(InstallationLifecycle.needsSetup(domain: "dev.pent.Tabora", defaults: defaults))
        XCTAssertFalse(NSApp.windows.contains { $0.delegate === guide && $0.isVisible })
    }

    @MainActor
    func testSetupCloseKeepsDraftUntilFinalPageEvenWithoutCapture() throws {
        _ = NSApplication.shared
        let defaults = MemoryInstallationDefaults()
        defaults.set(false, forKey: InstallationLifecycle.completionKey)
        var interruptions = 0, completions = 0
        let first = SetupGuide(defaults: defaults)
        first.onInterrupt = { interruptions += 1 }
        first.show()
        first.language = .korean
        first.gestures = true
        first.wantsCapture = false
        first.selected = []
        first.go(.options)
        try XCTUnwrap(NSApp.windows.first { $0.delegate === first }).performClose(nil)
        XCTAssertEqual(interruptions, 1)
        XCTAssertTrue(InstallationLifecycle.needsSetup(domain: "dev.pent.Tabora", defaults: defaults))
        let draft = try XCTUnwrap(SetupProgress.load(in: defaults))
        XCTAssertEqual(draft.stage, .options)
        XCTAssertEqual(draft.destination(trusted: false, hasCandidates: true, recordingReturn: false), .permission)
        XCTAssertEqual(draft.destination(trusted: true, hasCandidates: true, recordingReturn: false), .options)
        let resumed = SetupGuide(defaults: defaults)
        resumed.show()
        XCTAssertEqual(resumed.language, .korean)
        XCTAssertTrue(resumed.gestures)
        XCTAssertTrue(resumed.selected.isEmpty)
        XCTAssertFalse(resumed.wantsCapture)
        let resumedWindow = try XCTUnwrap(NSApp.windows.first { $0.delegate === resumed })
        resumed.prepareForTermination()
        resumedWindow.close()
        SetupProgress(stage: .finish, language: .korean, wantsCapture: false, login: false,
                      gestures: true, migration: false, selected: []).save(in: defaults)
        let final = SetupGuide(defaults: defaults, controlGranted: { true })
        final.onComplete = { completions += 1 }
        final.show()
        XCTAssertEqual(final.stage, .finish)
        XCTAssertFalse(InstallationLifecycle.needsSetup(domain: "dev.pent.Tabora", defaults: defaults))
        XCTAssertNil(SetupProgress.load(in: defaults))
        try XCTUnwrap(NSApp.windows.first { $0.delegate === final }).performClose(nil)
        XCTAssertEqual(completions, 1)
        XCTAssertFalse(final.openOperations)
    }

    @MainActor
    func testSetupGuideAdaptsToAppearanceWithoutOpeningSystemSettings() throws {
        _ = NSApplication.shared
        let guide = SetupGuide()
        let finder = try XCTUnwrap(guide.installed.first { $0.identity.bundleIdentifier == "com.apple.finder" })
        XCTAssertEqual(guide.selected, [finder.id])
        let host = NSHostingView(rootView: SetupGuideView(guide: guide))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 636, height: 622),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.titlebarAppearsTransparent = true
        window.animationBehavior = .none
        window.center()
        window.orderFront(nil)
        defer { window.close() }
        for language in AppLanguage.allCases {
            guide.language = language
            for stage in [SetupStage.welcome, .permission, .control, .desktop, .options, .sizes, .recording, .finish] {
                guide.stage = stage
                window.setContentSize(stage.panel == nil ? NSSize(width: 636, height: 622) : NSSize(width: 344, height: 610))
                for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                    window.appearance = NSAppearance(named: appearance)
                    RunLoop.main.run(until: Date().addingTimeInterval(0.06))
                    host.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                    if stage == .finish {
                        try exportReview(host, language.rawValue + "-" + appearance.rawValue + "-finish")
                    }
                    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let color = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: 30)?.usingColorSpace(.sRGB))
                    XCTAssertEqual(color.brightnessComponent < 0.5, appearance == .darkAqua, "\(language) \(stage)")
                    if let folder = ProcessInfo.processInfo.environment["TABORA_UI_SNAPSHOT_DIR"] {
                        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                        let prefix = language == .japanese ? "" : language.rawValue + "-"
                        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(prefix)\(stage)-\(appearance.rawValue).png"))
                    }
                }
            }
        }
    }

    func testSetupLayoutWithTilingHintOnMacOS15() throws {
        _ = NSApplication.shared
        for language in AppLanguage.allCases {
            let controller = InitialSetupWindowController(language: language, osMajor: 15)
            let window = try XCTUnwrap(controller.window)
            defer { window.close() }
            controller.perform(NSSelectorFromString("advance"))
            let root = try XCTUnwrap(window.contentView)
            root.layoutSubtreeIfNeeded()
            let stack = try XCTUnwrap(root.subviews.first as? NSStackView)
            let footer = try XCTUnwrap(root.subviews.last)
            XCTAssertTrue(stack.arrangedSubviews.contains { ($0 as? NSButton)?.action == NSSelectorFromString("openDesktop") })
            XCTAssertGreaterThanOrEqual(stack.frame.minY, footer.frame.maxY + 19)
            for field in stack.arrangedSubviews.compactMap({ $0 as? NSTextField }) {
                let size = try XCTUnwrap(field.cell).cellSize(forBounds: CGRect(x: 0, y: 0, width: field.bounds.width, height: 10000))
                XCTAssertGreaterThanOrEqual(field.bounds.height + 1, size.height)
            }
        }
    }

    func testSetupLayoutInEveryLanguageWithoutApplyingSettings() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        for language in AppLanguage.allCases {
            let controller = InitialSetupWindowController(language: language)
            let window = try XCTUnwrap(controller.window)
            window.animationBehavior = .none
            window.orderFront(nil)
            defer { window.close() }
            for step in 0...1 {
                let content = try XCTUnwrap(window.contentView)
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                content.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                let stack = try XCTUnwrap(content.subviews.first as? NSStackView)
                if step == 0 { try assertPatentNoticeFits(in: stack, language: language) }
                for view in stack.arrangedSubviews {
                    XCTAssertGreaterThan(view.frame.height, 0)
                    XCTAssertGreaterThanOrEqual(view.frame.minY, 0)
                    XCTAssertLessThanOrEqual(view.frame.maxY, stack.bounds.height + 1)
                }
                if let folder = ProcessInfo.processInfo.environment["TABORA_UI_SNAPSHOT_DIR"] {
                    let image = try observedImage(CGWindowID(window.windowNumber))
                    let bitmap = NSBitmapImageRep(cgImage: image)
                    let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    try data.write(to: URL(fileURLWithPath: folder)
                        .appendingPathComponent("setup-\(language.rawValue)-\(step).png"))
                }
                if step == 0 { controller.perform(NSSelectorFromString("advance")) }
            }
        }
    }
}

extension NativeWindowIntegrationTests {
    @MainActor func testGestureCommandNoticeMaterialsAndLanguages() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let original = L10n.language
        let notice = SplitLockNotice()
        defer { notice.orderOut(nil); L10n.language = original }
        for language in AppLanguage.allCases {
            L10n.language = language
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                notice.appearance = NSAppearance(named: appearance)
                for enabled in [true, false] {
                    notice.show(enabled: enabled, on: screen)
                    for opaque in [false, true] {
                        notice.applyMaterial(size: notice.frame.size, opaque: opaque)
                        let root = try XCTUnwrap(notice.contentView)
                        if #available(macOS 26, *) {
                            XCTAssertEqual(root is NSGlassEffectView, !opaque)
                        } else {
                            XCTAssertEqual(root is NSVisualEffectView, !opaque)
                        }
                        root.layoutSubtreeIfNeeded()
                        let text = try XCTUnwrap(descendants(root).compactMap { $0 as? NSTextField }.first)
                        XCTAssertEqual(text.stringValue, L10n.text(enabled ? "notice.split_lock.on" : "notice.split_lock.off"))
                        XCTAssertGreaterThanOrEqual(text.bounds.width, text.intrinsicContentSize.width)
                        XCTAssertTrue(root.bounds.contains(text.convert(text.bounds, to: root)))
                        XCTAssertEqual(notice.frame.midX, screen.visibleFrame.midX, accuracy: 1)
                        XCTAssertFalse(notice.isKeyWindow)
                        if language == .japanese, let folder = ProcessInfo.processInfo.environment["TABORA_UI_SNAPSHOT_DIR"] {
                            RunLoop.main.run(until: Date().addingTimeInterval(0.07))
                            let bitmap = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: root.bounds))
                            root.cacheDisplay(in: root.bounds, to: bitmap)
                            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                            let name = "notice-\(appearance.rawValue)-\(enabled)-\(opaque).png"
                            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))
                        }
                    }
                }
            }
        }
    }
}

extension NativeWindowIntegrationTests {
    func testRegionSelectionUsesPhysicalWindowAndOnlySurvivesExplicitOption() {
        _ = NSApplication.shared
        let picker = WindowPickerPanel()
        defer { picker.hide() }
        let screen = CGRect(x: 100, y: 120, width: 760, height: 500)
        let windows = (1...4).map { id in
            ManagedWindow(element: AXUIElementCreateApplication(getpid()), pid: getpid(),
                          title: "Identical", appIcon: nil, frame: screen, isMinimized: false,
                          isFullscreen: false, cgWindowID: CGWindowID(id))
        }
        let a = windows[0], b = windows[1], c = windows[2], d = windows[3]
        var selected: [(CGWindowID?, SnapZone)] = []
        let confirm: (ManagedWindow, SnapZone) -> Void = { selected.append(($0.cgWindowID, $1)) }
        func frames(_ zones: [SnapZone: [ManagedWindow]]) -> [SnapZone: CGRect] {
            Dictionary(uniqueKeysWithValues: zones.keys.map { ($0, $0.frame(in: screen)) })
        }
        func rebuild(_ zones: [SnapZone: [ManagedWindow]], option: Bool = true) {
            XCTAssertTrue(picker.updateLayout(preservingOptionSelection: option, windowsByZone: zones,
                zoneFrames: frames(zones), onCancel: {}, onSelect: confirm))
        }
        let split: [SnapZone: [ManagedWindow]] = [.bottomRight: [b, c, a], .topRight: [a, b], .topLeft: []]
        picker.show(windowsByZone: split, zoneFrames: frames(split), previewsEnabled: false,
                    previewProvider: { _, _ in nil }, onCancel: {}, onSelect: confirm)
        XCTAssertNil(picker.cursor)
        XCTAssertFalse(picker.moveOrConfirm(.down))
        XCTAssertTrue(picker.moveOrConfirm(.previous))
        XCTAssertEqual(picker.cursor, .init(region: 0, index: 1))
        XCTAssertTrue(picker.moveOrConfirm(.down))
        XCTAssertEqual(picker.cursor, .init(region: 1, index: 0))
        XCTAssertTrue(picker.moveOrConfirm(.next))
        XCTAssertTrue(picker.moveOrConfirm(.up)) // c missing above: first available
        XCTAssertEqual(picker.cursor, .init(region: 0, index: 0))
        XCTAssertTrue(picker.moveOrConfirm(.down))
        XCTAssertEqual(picker.cursor, .init(region: 1, index: 2))
        rebuild([.topRight: [a, b], .bottomRight: [d, a]])
        XCTAssertEqual(picker.cursor, .init(region: 1, index: 1))
        rebuild([.rightHalf: [b, d, a]])
        for key in [PickerKey.up, .down, .left, .right] {
            XCTAssertTrue(picker.moveOrConfirm(key))
            XCTAssertEqual(picker.cursor, .init(region: 0, index: 2))
        }
        rebuild(split)
        XCTAssertEqual(picker.cursor, .init(region: 0, index: 0))
        rebuild([.rightHalf: [c, d]])
        XCTAssertNil(picker.cursor)
        XCTAssertFalse(picker.moveOrConfirm(.confirm))
        XCTAssertTrue(picker.moveOrConfirm(.next))
        rebuild(split, option: false)
        XCTAssertNil(picker.cursor)
        XCTAssertTrue(picker.moveOrConfirm(.previous))
        XCTAssertTrue(picker.moveOrConfirm(.down))
        var ownerIsCurrent = true
        XCTAssertTrue(picker.moveOrConfirm(.confirm, validateReturn: { ownerIsCurrent }))
        XCTAssertTrue(picker.pendingReturnIsValid)
        ownerIsCurrent = false
        XCTAssertFalse(picker.pendingReturnIsValid)
        XCTAssertEqual(selected.count, 1)
        XCTAssertEqual(selected.first?.0, b.cgWindowID)
        XCTAssertEqual(selected.first?.1, .bottomRight)
        rebuild(split)
        XCTAssertNil(picker.cursor)
        XCTAssertTrue(picker.pendingReturnIsValid)
        XCTAssertFalse(picker.moveOrConfirm(.confirm))
        XCTAssertTrue(picker.moveOrConfirm(.next))
        XCTAssertEqual(picker.cursor, .init(region: 0, index: 0))
        picker.relinquishKeyboard()
        XCTAssertNil(picker.cursor)
        XCTAssertFalse(picker.moveOrConfirm(.confirm))
    }

    func testKeyboardInterruptionDisarmsOnlyCurrentReturnAndKeepsMouseAvailable() throws {
        let app = NSApplication.shared
        let existing = Set(app.windows.map(ObjectIdentifier.init))
        let picker = WindowPickerPanel()
        defer { picker.hide() }
        let frame = CGRect(x: 100, y: 120, width: 400, height: 300)
        let window = ManagedWindow(element: AXUIElementCreateApplication(getpid()), pid: getpid(),
            title: "Example", appIcon: nil, frame: frame, isMinimized: false, isFullscreen: false, cgWindowID: 1)
        var selections = 0
        func present() {
            picker.show(windowsByZone: [.rightHalf: [window]], zoneFrames: [.rightHalf: frame],
                        previewsEnabled: false, previewProvider: { _, _ in nil }, onCancel: {},
                        onSelect: { _, _ in selections += 1 })
            XCTAssertTrue(picker.moveOrConfirm(.next))
        }
        present()
        let old = picker.presentationGeneration
        XCTAssertTrue(picker.moveOrConfirm(.confirm, validateReturn: { true }))
        XCTAssertTrue(picker.hasPendingReturn)
        picker.keyboardInterrupted(generation: old)
        XCTAssertNil(picker.cursor)
        XCTAssertFalse(picker.pendingReturnIsValid)
        present()
        picker.keyboardInterrupted(generation: old)
        XCTAssertNotNil(picker.cursor)
        picker.keyboardInterrupted(generation: picker.presentationGeneration)
        XCTAssertFalse(picker.moveOrConfirm(.confirm))
        XCTAssertTrue(picker.isVisible)
        XCTAssertFalse(picker.hasPendingReturn)
        XCTAssertEqual(selections, 1)
        let panel = try XCTUnwrap(app.windows.first {
            !existing.contains(ObjectIdentifier($0)) && $0.isVisible && $0.frame == frame
        })
        let scroll = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? NSScrollView }.first)
        let card = try XCTUnwrap(scroll.documentView?.subviews.first as? NSButton)
        card.performClick(nil)
        XCTAssertEqual(selections, 2)
        XCTAssertTrue(picker.pendingReturnIsValid)
        XCTAssertFalse(picker.hasPendingReturn)
    }

    func testKeyboardPlacementScrollAndRebuild() throws {
        let app = NSApplication.shared
        let existing = Set(app.windows.map(ObjectIdentifier.init))
        let picker = WindowPickerPanel()
        defer { picker.hide() }
        let icon = try XCTUnwrap(NSImage(systemSymbolName: "app", accessibilityDescription: nil))
        let frame = CGRect(x: 150, y: 150, width: 420, height: 280)
        let windows = (1...38).map { i in
            ManagedWindow(element: AXUIElementCreateApplication(getpid()), pid: getpid(),
                title: "Example \(i)", appIcon: icon, frame: frame, isMinimized: false,
                isFullscreen: false, cgWindowID: CGWindowID(i))
        }
        var confirmed: [String] = []
        picker.show(windowsByZone: [.topLeft: windows, .topRight: [windows[0]]],
                    zoneFrames: [.topLeft: frame, .topRight: frame.offsetBy(dx: 420, dy: 0)],
                    previewsEnabled: false, previewProvider: { _, _ in nil }, onCancel: {},
                    onSelect: { window, zone in confirmed.append(zone.rawValue + window.title) })
        XCTAssertFalse(picker.moveOrConfirm(.confirm))
        for _ in windows { XCTAssertTrue(picker.moveOrConfirm(.next)) }
        let panel = try XCTUnwrap(app.windows.first { !existing.contains(ObjectIdentifier($0)) && $0.frame == frame })
        let root = try XCTUnwrap(panel.contentView)
        let scroll = try XCTUnwrap(root.subviews.compactMap { $0 as? NSScrollView }.first)
        let canvas = try XCTUnwrap(scroll.documentView)
        let selected = try XCTUnwrap(canvas.subviews.last)
        XCTAssertTrue(scroll.documentVisibleRect.contains(selected.frame))
        XCTAssertGreaterThan(scroll.documentVisibleRect.minY, 0)
        XCTAssertEqual(selected.layer?.borderWidth, 3)
        try exportReview(root, "picker")
        XCTAssertTrue(picker.moveOrConfirm(.next))
        XCTAssertEqual(picker.cursor, .init(region: 0, index: 0))
        XCTAssertTrue(picker.moveOrConfirm(.previous))
        XCTAssertEqual(picker.cursor, .init(region: 0, index: 37))
        XCTAssertTrue(picker.moveOrConfirm(.right))
        XCTAssertEqual(picker.cursor, .init(region: 1, index: 0))
        XCTAssertTrue(picker.moveOrConfirm(.left))
        XCTAssertEqual(picker.cursor, .init(region: 0, index: 0))
        XCTAssertTrue(picker.moveOrConfirm(.previous))
        XCTAssertTrue(picker.moveOrConfirm(.confirm))
        XCTAssertFalse(picker.moveOrConfirm(.confirm))
        XCTAssertEqual(confirmed, ["topLeftExample 38"])
        XCTAssertTrue(picker.updateLayout(windowsByZone: [.leftHalf: windows], zoneFrames: [.leftHalf: frame],
            onCancel: {}, onSelect: { _, _ in XCTFail("Stale selection") }))
        XCTAssertNil(picker.cursor)
        XCTAssertFalse(picker.moveOrConfirm(.confirm))
        picker.hide()
        XCTAssertFalse(picker.moveOrConfirm(.next))
    }
}

extension NativeWindowIntegrationTests {
    @MainActor
    func testGuideAndDragDetectionUseSamePlacementPreview() throws {
        _ = NSApplication.shared
        let settings = AppSettings(defaults: MemoryInstallationDefaults())
        let size = PreviewWindow.screenSize
        for theme in [ColorScheme.light, .dark] {
            let appearance = try XCTUnwrap(NSAppearance(named: theme == .light ? .aqua : .darkAqua))
            for scale in [1, 2] {
                let view = Canvas { context, _ in
                    for row in 0..<2 {
                        var part = context
                        part.translateBy(x: 0, y: CGFloat(row) * size.height)
                        part.fill(Path(CGRect(origin: .zero, size: size)), with: .color(PreviewWindow.screenBackground))
                        DragDetectionExample.draw(part, size: size, scene: row == 0 ? .edge : .corner,
                                                  time: 2.92, settings: settings)
                        part.translateBy(x: size.width, y: 0)
                        GuideDrawing.draw(row == 0 ? .edgePlacement : .corner, in: part, size: size, phase: 0.46)
                    }
                }.frame(width: size.width * 2, height: size.height * 2).environment(\.colorScheme, theme)
                let renderer = ImageRenderer(content: view)
                renderer.scale = CGFloat(scale)
                var result: CGImage?
                appearance.performAsCurrentDrawingAppearance { result = renderer.cgImage }
                let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(result))
                func rgb(_ x: Int, _ y: Int) throws -> [CGFloat] {
                    let c = try XCTUnwrap(bitmap.colorAt(x: x*scale, y: y*scale)?.usingColorSpace(.sRGB))
                    return [c.redComponent, c.greenComponent, c.blueComponent]
                }
                // Check the fill, stroke and overlap with the dragged window. The detection
                // settings also highlight the trigger strip outside the miniature work area.
                for row in 0..<2 {
                    let y = row * Int(size.height)
                    let fill = try rgb(90, y+32)
                    let edge = try rgb(8, y+32)
                    XCTAssertGreaterThan(abs(fill[0] - edge[0]), 0.08)
                    for (x, dy) in [(90, 32), (8, 32), (22, row == 0 ? 84 : 34)] {
                        let reference = try rgb(x, y+dy)
                        let guide = try rgb(x+Int(size.width), y+dy)
                        for (a, b) in zip(reference, guide) {
                            XCTAssertEqual(a, b, accuracy: 2.0/255, "row=\(row) x=\(x) y=\(dy) scale=\(scale)")
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testGuideFilmstripInBothAppearances() throws {
        _ = NSApplication.shared
        let original = L10n.language
        defer { L10n.language = original }
        let phases: [CGFloat] = [0.08, 0.31, 0.42, 0.54, 0.56, 0.69, 0.84, 0.97]
        let topics = GuideTopic.allCases
        for theme in [ColorScheme.light, .dark] {
            for language in AppLanguage.allCases {
                L10n.language = language
                let view = Canvas { context, _ in
                    for (row, topic) in topics.enumerated() {
                        for (col, t) in phases.enumerated() {
                            var part = context
                            part.translateBy(x: CGFloat(col*228), y: CGFloat(row*144))
                            part.fill(Path(CGRect(origin: .zero, size: PreviewWindow.screenSize)),
                                      with: .color(PreviewWindow.screenBackground))
                            GuideDrawing.draw(topic, in: part, size: PreviewWindow.screenSize, phase: t)
                        }
                    }
                }.frame(width: CGFloat(phases.count*228), height: CGFloat(topics.count*144))
                    .environment(\.colorScheme, theme)
                let renderer = ImageRenderer(content: view)
                let appearance = try XCTUnwrap(NSAppearance(named: theme == .light ? .aqua : .darkAqua))
                var result: CGImage?
                appearance.performAsCurrentDrawingAppearance { result = renderer.cgImage }
                let image = NSBitmapImageRep(cgImage: try XCTUnwrap(result))
                XCTAssertEqual(image.pixelsWide, phases.count*228)
                for row in topics.indices {
                    for col in phases.indices {
                        let pixel = try XCTUnwrap(image.colorAt(x: col*228+110, y: row*144+68))
                        XCTAssertGreaterThan(pixel.alphaComponent, 0.99)
                    }
                }
                if let folder = ProcessInfo.processInfo.environment["TABORA_GUIDE_REVIEW"] {
                    let file = language.rawValue + (theme == .light ? "-light" : "-dark") + "-frames.png"
                    try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(file))
                }
            }
        }
    }
}
