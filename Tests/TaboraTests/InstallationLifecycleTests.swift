import AppKit
import XCTest
@testable import Tabora

final class MemoryInstallationDefaults: UserDefaults {
    var values: [String: Any] = [:]
    override func persistentDomain(forName domainName: String) -> [String: Any]? { values }
    override func removePersistentDomain(forName domainName: String) { values.removeAll() }
    override func removeObject(forKey defaultName: String) { values.removeValue(forKey: defaultName) }
    override func object(forKey defaultName: String) -> Any? { values[defaultName] }
    override func synchronize() -> Bool { true }
    override func set(_ value: Any?, forKey defaultName: String) { values[defaultName] = value }
}

final class InstallationLifecycleTests: XCTestCase {
    func testResumeDoesNotRepeatCaptureRequestOrApplyMissingCandidates() {
        func resume(_ stage: SetupStage, returning: Bool = false) -> SetupStage {
            SetupProgress(stage: stage, language: .english, wantsCapture: true, login: false,
                          gestures: false, migration: false, selected: [])
                .destination(trusted: true, hasCandidates: false, recordingReturn: returning)
        }
        XCTAssertEqual(resume(.recording), .recording)
        XCTAssertEqual(resume(.recording, returning: true), .finish)
        XCTAssertEqual(resume(.control), .desktop)
        XCTAssertEqual(resume(.sizes), .options)
        XCTAssertEqual(resume(.welcome), .welcome)
    }

    func testRecordingReturnIsScopedAndAcceptsPreviousGuideFlag() {
        let defaults = MemoryInstallationDefaults()
        XCTAssertNil(RecordingReturn.pending(in: defaults))
        defaults.set(true, forKey: "resumeAfterRecordingRequest")
        XCTAssertEqual(RecordingReturn.pending(in: defaults), .guide)
        RecordingReturn.general.save(in: defaults)
        RecordingReturn.guide.clear(in: defaults)
        XCTAssertEqual(RecordingReturn.pending(in: defaults), .general)
        RecordingReturn.general.clear(in: defaults)
        XCTAssertNil(RecordingReturn.pending(in: defaults))
    }

    func testFreshInstallationRemainsPendingAfterLocalizationAndCancellation() {
        let defaults = MemoryInstallationDefaults()
        XCTAssertTrue(InstallationLifecycle.needsSetup(domain: "dev.pent.Tabora", defaults: defaults))
        XCTAssertTrue(defaults.values.isEmpty)
        defaults.set(false, forKey: InstallationLifecycle.completionKey)
        defaults.set("en", forKey: "appLanguage")
        XCTAssertTrue(InstallationLifecycle.needsSetup(domain: "dev.pent.Tabora", defaults: defaults))
        defaults.set(true, forKey: InstallationLifecycle.completionKey)
        XCTAssertFalse(InstallationLifecycle.needsSetup(domain: "dev.pent.Tabora", defaults: defaults))
    }
    func testExistingInstallationMigratesWithoutWizard() {
        let defaults = MemoryInstallationDefaults()
        defaults.set(false, forKey: "windowPreviewsEnabled")
        XCTAssertFalse(InstallationLifecycle.needsSetup(domain: "dev.pent.Tabora", defaults: defaults))
        XCTAssertEqual(defaults.values["windowPreviewsEnabled"] as? Bool, false)
        XCTAssertNil(defaults.values[InstallationLifecycle.completionKey])
    }
    func testExistingRecordsAndUnbundledExecutablesDoNotStartSetup() {
        let defaults = MemoryInstallationDefaults()
        XCTAssertFalse(InstallationLifecycle.needsSetup(domain: "dev.pent.Tabora.community", defaults: defaults, hasExistingRecords: true))
        let empty = MemoryInstallationDefaults()
        XCTAssertFalse(InstallationLifecycle.needsSetup(domain: nil, defaults: empty))
        XCTAssertFalse(InstallationLifecycle.needsSetup(domain: "another.app", defaults: empty))
        XCTAssertTrue(empty.values.isEmpty)
    }
    func testNoticeRevisionIsIndependentFromSetupAndLanguage() {
        let defaults = MemoryInstallationDefaults()
        let domain = "dev.pent.Tabora"
        defaults.set("1", forKey: AppInformationNotice.viewedRevisionKey)
        defaults.set(true, forKey: InstallationLifecycle.completionKey)
        XCTAssertFalse(InstallationLifecycle.needsSetup(domain: domain, defaults: defaults))
        XCTAssertTrue(AppInformationNotice.needsPresentation(domain: domain, defaults: defaults))
        // Merely checking/presenting does not record a viewed revision.
        XCTAssertTrue(AppInformationNotice.needsPresentation(domain: domain, defaults: defaults))
        AppInformationNotice.markViewed(defaults: defaults)
        defaults.set("en", forKey: "appLanguage")
        XCTAssertFalse(AppInformationNotice.needsPresentation(domain: domain, defaults: defaults))
        XCTAssertTrue(AppInformationNotice.needsPresentation(domain: domain, defaults: defaults, revision: "next-substantive-revision"))
        XCTAssertFalse(AppInformationNotice.needsPresentation(domain: nil, defaults: defaults))
        XCTAssertFalse(AppInformationNotice.needsPresentation(domain: "other.app", defaults: defaults))
    }

    func testLegacyMigrationDoesNotPretendInformationWasViewed() {
        let defaults = MemoryInstallationDefaults()
        defaults.set(false, forKey: "windowPreviewsEnabled")
        XCTAssertFalse(InstallationLifecycle.needsSetup(domain: "dev.pent.Tabora", defaults: defaults))
        XCTAssertTrue(AppInformationNotice.needsPresentation(domain: "dev.pent.Tabora", defaults: defaults))
        XCTAssertNil(defaults.values[AppInformationNotice.viewedRevisionKey])
    }

    func testRatioOnlyRemovalIncludesDisconnectedDisplaysAndPreservesOtherSettings() throws {
        let defaults = MemoryInstallationDefaults()
        let domain = "dev.pent.Tabora.community"
        defaults.values = ["splitRatio.internal": ["left": 70], "splitRatio.offline": ["top": 35],
                           "occupiedReplacementEnabled": true, AppInformationNotice.viewedRevisionKey: "seen"]
        try AppRemoval.removeDisplayRatios(domain: domain, defaults: defaults)
        XCTAssertEqual(Set(defaults.values.keys), ["occupiedReplacementEnabled", AppInformationNotice.viewedRevisionKey])
    }

    func testSettingsResetPreservesOnlyActuallyViewedRevisionAndUninstallClearsIt() throws {
        let defaults = MemoryInstallationDefaults()
        let domain = "dev.pent.Tabora"
        defaults.set("older-revision", forKey: AppInformationNotice.viewedRevisionKey)
        defaults.set(true, forKey: "windowPreviewsEnabled")
        try AppRemoval.resetPreferences(domain: domain, defaults: defaults, preservingInstallationState: true)
        XCTAssertNil(defaults.values["windowPreviewsEnabled"])
        XCTAssertEqual(defaults.values[AppInformationNotice.viewedRevisionKey] as? String, "older-revision")
        XCTAssertTrue(AppInformationNotice.needsPresentation(domain: domain, defaults: defaults))
        XCTAssertFalse(InstallationLifecycle.needsSetup(domain: domain, defaults: defaults))
        try AppRemoval.resetPreferences(domain: domain, defaults: defaults, preservingInstallationState: false)
        XCTAssertTrue(defaults.values.isEmpty)
        XCTAssertTrue(InstallationLifecycle.needsSetup(domain: domain, defaults: defaults))
        XCTAssertTrue(AppInformationNotice.needsPresentation(domain: domain, defaults: defaults))
    }
}
