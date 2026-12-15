import SwiftUI
import AppKit
import ServiceManagement
import TaboraInstallKit
import XCTest

@testable import Tabora

final class DistributionTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("TaboraQA-" + UUID().uuidString)
    private let prefs = MemoryInstallationDefaults()
    private func product(
        _ version: String = "1.0.0", _ build: Int = 7,
        community: Bool = false, legacy: Bool = false
    ) throws -> Product {
        var info: [String: Any] = [
            "CFBundleIdentifier": community ? Product.community : Product.official,
            "TaboraEdition": community ? "community" : "official",
            "CFBundleShortVersionString": version, "CFBundleVersion": String(build),
        ]
        if !legacy {
            info["TaboraGeneration"] = 1
            info["TaboraSigning"] = community ? "adhoc-v1" : "developerID-v1"
        }
        return try Product(info: info, allowLegacy: true)
    }
    private func journal(_ version: String = "1.0.0", _ build: Int = 7) throws -> InstallationJournal {
        try InstallationJournal(current: product(version, build), root: root, defaults: prefs, preferenceRoot: root)
    }

    func testGenerationBeforeVersionAndDifferentDomains() throws {
        let v1 = try product()
        XCTAssertEqual(try v1.change(from: product("0.0.5", 5, legacy: true)), .project)
        XCTAssertEqual(try v1.change(from: product("1.0.0", 100, legacy: true)), .project)
        XCTAssertEqual(try v1.change(from: product("3.3.2", 101, legacy: true)), .project)
        XCTAssertEqual(try product("1.0.1", 8).change(from: v1), .upgrade)
        XCTAssertEqual(try product("0.0.10", 10).change(from: product("0.0.9", 9)), .upgrade)
        XCTAssertEqual(try v1.change(from: v1), .same)
        XCTAssertThrowsError(try v1.change(from: product(community: true)))
        XCTAssertThrowsError(try v1.change(from: product("1.0.1", 8)))
        XCTAssertThrowsError(try product("0.0.x"))
    }

    func testFirstLaunchResumeThenOneHundredOrdinaryLaunches() throws {
        let first = try journal()
        XCTAssertEqual(first.value.phase, .initial)
        XCTAssertTrue(prefs.values.isEmpty)
        prefs.values["appLanguage"] = "ja"
        XCTAssertEqual(try journal().value.phase, .initial)
        try first.advance(.ready)
        let data = try Data(contentsOf: first.url)
        for _ in 0..<100 { XCTAssertEqual(try journal().value.phase, .ready) }
        XCTAssertEqual(try Data(contentsOf: first.url), data)
        XCTAssertEqual(try journal("1.0.1", 8).value.phase, .ready)
        XCTAssertThrowsError(try journal())
    }

    func testOldUserResumesAtPermissionWithoutReapplyingPreferences() throws {
        prefs.values = ["windowPreviewsEnabled": true, "initialSetupCompleted": true]
        let prior = try journal()
        XCTAssertEqual(prior.value.phase, .migration)
        try prior.advance(.control)
        let resumed = try journal()
        XCTAssertEqual(resumed.value.phase, .control)
        try resumed.advance(.recording)
        let recording = try journal("1.0.1", 8)
        XCTAssertNil(recording.value.completed)
        XCTAssertEqual(recording.value.phase, .recording)
        try recording.advance(.ready)
        XCTAssertEqual(try journal("1.0.1", 8).value.completed, try product("1.0.1", 8))
        XCTAssertEqual(prefs.values.count, 2)
    }

    func testOldCommunityDoesNotMigrateOrAffectOfficial() throws {
        prefs.values = ["initialSetupCompleted": true]
        let community = try InstallationJournal(
            current: product(community: true), root: root, defaults: prefs, preferenceRoot: root)
        XCTAssertEqual(community.value.phase, .ready)
        XCTAssertEqual(try journal().value.phase, .migration)
    }

    func testInterruptedInitialSetupAndSettingsReset() throws {
        prefs.values = ["initialSetupCompleted": false, "appLanguage": "en"]
        let first = try journal()
        XCTAssertEqual(first.value.phase, .initial)
        prefs.values["initialSetupCompleted"] = true
        XCTAssertEqual(try journal().value.phase, .ready)
        try AppRemoval.resetPreferences(domain: Product.official, defaults: prefs, preservingInstallationState: true)
        XCTAssertEqual(try journal().value.phase, .ready)
    }

    func testUnreadableRecordsAndPreferencesCannotInventFirstLaunch() throws {
        let folder = root.appendingPathComponent(Product.official)
        try LocalFiles.ensureFolder(folder)
        let records = folder.appendingPathComponent("constraints-v1.json")
        try Data("invalid".utf8).write(to: records)
        XCTAssertThrowsError(try journal())
        XCTAssertFalse(try LocalFiles.exists(folder.appendingPathComponent("installation-v1.json")))
        try Data(#"{"schemaVersion":1,"records":[]}"#.utf8).write(to: records)
        XCTAssertEqual(try journal().value.phase, .migration)
        XCTAssertTrue(prefs.values.isEmpty)
    }

    func testBrokenJournalCannotBecomeLegacy() throws {
        let file = try journal().url
        let damaged = Data("{".utf8)
        try damaged.write(to: file)
        XCTAssertThrowsError(try journal())
        XCTAssertEqual(try Data(contentsOf: file), damaged)
        XCTAssertTrue(prefs.values.isEmpty)
    }

    func testUnreadableDefaultsAndProgressDoNotCreateFiles() throws {
        try LocalFiles.ensureFolder(root)
        prefs.values["initialSetupProgress.v1"] = Data([0])
        XCTAssertThrowsError(try journal())
        prefs.values = [:]
        try Data("bad".utf8).write(to: root.appendingPathComponent(Product.official + ".plist"))
        XCTAssertThrowsError(try journal())
        XCTAssertFalse(try LocalFiles.exists(root.appendingPathComponent(Product.official), directory: true))
    }

    func testSharedLockIsScopedAndReleasedOnClose() throws {
        var first: SessionLock? = try SessionLock("running.lock", root: root)
        XCTAssertNotNil(first)
        XCTAssertThrowsError(try SessionLock("running.lock", root: root))
        XCTAssertNoThrow(try SessionLock("running.lock", root: root.appendingPathComponent("other")))
        first = nil
        XCTAssertNoThrow(try SessionLock("running.lock", root: root))
    }

    func testLocationValidation() {
        let apps = root.appendingPathComponent("Applications")
        for file in ["Applications/Tabora.app", "Applications/Utilities/Tabora.app"] {
            XCTAssertTrue(LocalFiles.installed(root.appendingPathComponent(file), roots: [apps]))
        }
        for file in [
            "Applications other/Tabora.app", "Applications/A.app/Contents/Tabora.app",
            "AppTranslocation/Tabora.app", "Downloads/Tabora.app", "Applications/.Tabora-stage-test/Tabora.app",
        ] {
            XCTAssertFalse(LocalFiles.installed(root.appendingPathComponent(file), roots: [apps]))
        }
    }

    func testExclusiveCreateAndFailureRollback() throws {
        try LocalFiles.ensureFolder(root)
        let source = root.appendingPathComponent("source")
        let destination = root.appendingPathComponent("destination")
        try Data("new".utf8).write(to: source)
        try Data("old".utf8).write(to: destination)
        let tx = Replacement(source: source, destination: destination)
        XCTAssertThrowsError(try tx.commit(replacing: false, checkTarget: {}, verify: { _ in }))
        XCTAssertThrowsError(try tx.commit(replacing: true, checkTarget: { throw InstallError.busy }, verify: { _ in }))
        XCTAssertThrowsError(
            try tx.commit(
                replacing: true, checkTarget: {},
                verify: { url in
                    if url == destination { throw InstallError.invalid }
                }))
        XCTAssertEqual(try Data(contentsOf: destination), Data("old".utf8))
        let backup = try tx.commit(replacing: true, checkTarget: {}, verify: { _ in })
        XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent("destination")), Data("old".utf8))
        XCTAssertEqual(try Data(contentsOf: destination), Data("new".utf8))
    }

    private final class Service: LoginItemService {
        var status = SMAppService.Status.notRegistered
        func register() throws { status = .enabled }
        func unregister() throws { status = .notRegistered }
    }
    func testCannotRegisterTwoLoginItemsOrClearOtherOwner() throws {
        let file = root.appendingPathComponent("login")
        let a = Service()
        let b = Service()
        try LoginOwnership.update(true, domain: Product.official, service: a, url: file)
        XCTAssertThrowsError(try LoginOwnership.update(true, domain: Product.community, service: b, url: file))
        XCTAssertEqual(b.status, .notRegistered)
        try LoginOwnership.update(false, domain: Product.community, service: b, url: file)
        XCTAssertEqual(try LoginOwnership.owner(at: file), Product.official)
        try LoginOwnership.update(false, domain: Product.official, service: a, url: file)
        try LoginOwnership.update(true, domain: Product.community, service: b, url: file)
        XCTAssertEqual(try LoginOwnership.owner(at: file), Product.community)
    }

    @MainActor func testMigrationDoesNotSkipControlOrDemandOptionalCapture() {
        for trusted in [false, true] {
            for wanted in [false, true] {
                for allowed in [false, true] {
                    for skip in [false, true] {
                        let destination = SetupGuide.upgradeDestination(
                            trusted: trusted, wantsCapture: wanted,
                            capture: allowed, skipCapture: skip)
                        if !trusted {
                            XCTAssertEqual(destination, .control)
                        } else if !wanted || allowed || skip {
                            XCTAssertEqual(destination, .finish)
                        } else {
                            XCTAssertEqual(destination, .recording)
                        }
                    }
                }
            }
        }
    }

    @MainActor func testUpgradeWindowCloseNeverStartsOrFinishesIncompleteSetup() throws {
        _ = NSApplication.shared
        prefs.set(true, forKey: InstallationLifecycle.completionKey)
        let migration = try journal()
        let guide = SetupGuide(upgrade: migration, defaults: prefs)
        var completed = 0
        var interrupted = 0
        guide.onComplete = { completed += 1 }
        guide.onInterrupt = { interrupted += 1 }
        guide.show()
        XCTAssertFalse(guide.firstRun)
        XCTAssertEqual(guide.stage, .welcome)
        XCTAssertTrue(guide.installed.isEmpty)
        guide.completeChoices()
        guide.finish()
        let window = try XCTUnwrap(NSApp.windows.first { $0.delegate === guide })
        window.performClose(nil)
        XCTAssertEqual(interrupted, 1)
        XCTAssertEqual(completed, 0)
        XCTAssertEqual(try journal().value.phase, .migration)
    }

    func testInstallerLockAndProcessLockUseDifferentFiles() throws {
        let session = try SessionLock("running.lock", root: root)
        let installer = try SessionLock("install.lock", root: root)
        try withExtendedLifetime((session, installer)) {
            XCTAssertThrowsError(try SessionLock("install.lock", root: root))
            XCTAssertThrowsError(try SessionLock("running.lock", root: root))
        }
    }
}

extension DistributionTests {
    @MainActor func testUpgradeGuideInAllLanguagesWithoutRequestingAccess() throws {
        _ = NSApplication.shared
        prefs.set(true, forKey: InstallationLifecycle.completionKey)
        let migration = try journal()
        for (major, minor) in [(13, 6), (26, 0), (27, 2), (27, 3)] {
            let os = OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0)
            let guide = SetupGuide(upgrade: migration, defaults: prefs, osVersion: os)
            let host = NSHostingView(rootView: SetupGuideView(guide: guide, applicationName: "Tabora"))
            host.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 344, height: 610),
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
                for stage in [SetupStage.welcome, .control, .recording, .finish] {
                    window.setContentSize(stage.panel == nil ? NSSize(width: 636, height: 622) : NSSize(width: 344, height: 610))
                    guide.stage = stage
                    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                        window.appearance = NSAppearance(named: appearance)
                        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                        host.layoutSubtreeIfNeeded()
                        window.displayIfNeeded()
                        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                        host.cacheDisplay(in: host.bounds, to: bitmap)
                        let color = try XCTUnwrap(bitmap.colorAt(x: 30, y: 30)?.usingColorSpace(.sRGB))
                        XCTAssertEqual(color.brightnessComponent < 0.5, appearance == .darkAqua)
                        if let folder = ProcessInfo.processInfo.environment["TABORA_UI_SNAPSHOT_DIR"] {
                            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                            let name = "\(major).\(minor)-\(language.rawValue)-\(stage)-\(appearance.rawValue).png"
                            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))
                        }
                    }
                }
            }
        }
        XCTAssertEqual(try journal().value.phase, .migration)
    }
}

extension DistributionTests {
    func testInstallerLanguagePreferenceAndTransientHint() throws {
        for language in AppLanguage.allCases {
            XCTAssertEqual(AppLanguage.preferred(stored: language.rawValue, system: ["fr"]), language)
            XCTAssertEqual(AppLanguage.hint(in: ["Tabora", language.setupArgument]), language)
            XCTAssertFalse(language.setupArgument.hasPrefix("-"))
        }
        XCTAssertNil(AppLanguage.hint(in: ["tabora-setup-language=unknown"]))
        XCTAssertEqual(AppLanguage.preferred(stored: nil, system: ["zh-Hant-TW"]), .traditionalChinese)
        XCTAssertEqual(AppLanguage.preferred(stored: "invalid", system: ["ko"]), .japanese)
    }

    func testActiveLoginConflictPreservesBothRegistrationsAndOwner() throws {
        let file = root.appendingPathComponent("login")
        let a = Service()
        let b = Service()
        try LoginOwnership.update(true, domain: Product.official, service: a, url: file)
        b.status = .requiresApproval
        XCTAssertThrowsError(try LoginOwnership.reconcile(domain: Product.community, service: b, url: file)) {
            XCTAssertEqual($0 as? InstallError, .conflict)
        }
        XCTAssertEqual(a.status, .enabled)
        XCTAssertEqual(b.status, .requiresApproval)
        XCTAssertEqual(try LoginOwnership.owner(at: file), Product.official)
        a.status = .notRegistered
        try LoginOwnership.reconcile(domain: Product.official, service: a, url: file)
        try LoginOwnership.reconcile(domain: Product.community, service: b, url: file)
        XCTAssertEqual(try LoginOwnership.owner(at: file), Product.community)
    }

    @MainActor func testRecheckCannotPromptOrSkipRequiredControl() throws {
        _ = NSApplication.shared
        for upgrading in [false, true] {
            prefs.set(true, forKey: InstallationLifecycle.completionKey)
            let migration = upgrading ? try journal() : nil
            let guide = SetupGuide(upgrade: migration, defaults: prefs,
                                   controlGranted: { false }, recordingGranted: { XCTFail(); return true })
            guide.stage = .control
            guide.wantsCapture = true
            guide.trusted = true
            guide.checkControl()
            XCTAssertEqual(guide.stage, .control)
            XCTAssertFalse(guide.trusted)
            XCTAssertEqual(guide.message, guide.text("guide.controlRetry"))
            if let migration { XCTAssertEqual(migration.value.phase, .migration) }
        }
    }

    @MainActor func testUpgradeLanguageCommitPermissionOrderAndSkip() throws {
        _ = NSApplication.shared
        let previous = L10n.language
        defer { L10n.language = previous }
        prefs.set(true, forKey: InstallationLifecycle.completionKey)
        prefs.set("ja", forKey: AppLanguage.defaultsKey)
        let migration = try journal()
        var trusted = false
        var probes = 0
        let guide = SetupGuide(upgrade: migration, defaults: prefs,
                               controlGranted: { trusted }, recordingGranted: { probes += 1; return false })
        guide.show()
        let window = try XCTUnwrap(NSApp.windows.first { $0.delegate === guide })
        defer { guide.prepareForTermination(); window.close() }
        guide.wantsCapture = true
        guide.language = .korean
        XCTAssertEqual(prefs.values[AppLanguage.defaultsKey] as? String, "ja")
        guide.beginUpgrade()
        XCTAssertEqual(prefs.values[AppLanguage.defaultsKey] as? String, "ko")
        XCTAssertEqual(try journal().value.phase, .control)
        XCTAssertEqual(probes, 0)
        // Drive successive transitions synchronously before any panel opens.
        guide.transitioning = false
        trusted = true
        guide.checkControl()
        XCTAssertEqual(try journal().value.phase, .recording)
        XCTAssertEqual(probes, 1)
        guide.transitioning = false
        trusted = false
        guide.continueUpgrade(skipCapture: true)
        XCTAssertEqual(try journal().value.phase, .control)
        guide.transitioning = false
        trusted = true
        guide.checkControl()
        XCTAssertEqual(try journal().value.phase, .ready)
        XCTAssertEqual(probes, 1)
        XCTAssertEqual(guide.stage, .finish)
    }

    @MainActor func testCommittedDraftNeedsControlAgainWithoutReapplyingPreferences() throws {
        _ = NSApplication.shared
        for destination in [SetupStage.recording, .finish] {
            prefs.set(false, forKey: InstallationLifecycle.completionKey)
            SetupProgress(stage: destination, language: .english, wantsCapture: true, login: true,
                          gestures: true, migration: false, selected: []).save(in: prefs)
            let guide = SetupGuide(defaults: prefs, controlGranted: { false },
                                   recordingGranted: { XCTFail(); return true })
            guide.show()
            let window = try XCTUnwrap(NSApp.windows.first { $0.delegate === guide })
            XCTAssertEqual(guide.stage, .control)
            XCTAssertTrue(guide.isRecoveringControl)
            guide.go(.options)
            XCTAssertEqual(guide.stage, .control)
            guide.prepareForTermination()
            window.close()
            XCTAssertEqual(SetupProgress.load(in: prefs)?.stage, destination)
            XCTAssertEqual(prefs.values[InstallationLifecycle.completionKey] as? Bool, false)
        }
    }
}
