import Foundation
import XCTest
@testable import Tabora

final class LocalizationTests: XCTestCase {
    private let languages = ["ja", "en", "ko", "zh-Hans", "zh-Hant"]

    func testInitialLanguageMappingUsesOnlyPrimaryPreferredLanguage() {
        XCTAssertEqual(AppLanguage.initialLanguage(from: "ja-JP"), .japanese)
        XCTAssertEqual(AppLanguage.initialLanguage(from: "en-US"), .english)
        XCTAssertEqual(AppLanguage.initialLanguage(from: "ko-KR"), .korean)
        XCTAssertEqual(AppLanguage.initialLanguage(from: "zh-Hans-CN"), .simplifiedChinese)
        XCTAssertEqual(AppLanguage.initialLanguage(from: "zh-CN"), .simplifiedChinese)
        XCTAssertEqual(AppLanguage.initialLanguage(from: "zh-SG"), .simplifiedChinese)
        XCTAssertEqual(AppLanguage.initialLanguage(from: "zh-Hant-TW"), .traditionalChinese)
        XCTAssertEqual(AppLanguage.initialLanguage(from: "zh-TW"), .traditionalChinese)
        XCTAssertEqual(AppLanguage.initialLanguage(from: "zh-HK"), .traditionalChinese)
        XCTAssertEqual(AppLanguage.initialLanguage(from: "zh-MO"), .traditionalChinese)
        XCTAssertEqual(AppLanguage.initialLanguage(from: "fr-FR"), .japanese)
        XCTAssertEqual(AppLanguage.initialLanguage(from: nil), .japanese)
    }

    func testSelectedLanguageIsStoredOnceAndDoesNotFollowLaterSystemChanges() {
        let suiteName = "LocalizationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(
            AppLanguage.selected(
                defaults: defaults,
                preferredLanguages: ["ko-KR"]
            ),
            .korean
        )
        XCTAssertEqual(
            AppLanguage.selected(
                defaults: defaults,
                preferredLanguages: ["en-US"]
            ),
            .korean
        )
    }

    func testInvalidStoredLanguageRepairsToJapanese() {
        let suiteName = "LocalizationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set("unsupported", forKey: AppLanguage.defaultsKey)

        XCTAssertEqual(AppLanguage.selected(defaults: defaults), .japanese)
        XCTAssertEqual(
            defaults.string(forKey: AppLanguage.defaultsKey),
            AppLanguage.japanese.rawValue
        )
        XCTAssertEqual(
            defaults.stringArray(forKey: "AppleLanguages"),
            [AppLanguage.japanese.rawValue]
        )
    }

    func testEveryLanguageHasExactlyTheSameLocalizationKeysAndPlaceholders() throws {
        let tables = try Dictionary(uniqueKeysWithValues: languages.map {
            ($0, try localizationTable(language: $0, name: "Localizable"))
        })
        let japanese = try XCTUnwrap(tables["ja"])
        XCTAssertFalse(japanese.isEmpty)

        let expectedPlaceholders = japanese.mapValues(placeholders)
        for language in languages where language != "ja" {
            let table = try XCTUnwrap(tables[language])
            XCTAssertEqual(Set(table.keys), Set(japanese.keys), language)
            for key in japanese.keys {
                XCTAssertEqual(
                    placeholders(in: table[key] ?? ""),
                    expectedPlaceholders[key],
                    "\(language): \(key)"
                )
            }
        }
    }

    func testWindowControlPermissionNamesAcrossOSVersions() throws {
        for (major, minor, key) in [(13, 0, "guide.access"), (15, 6, "guide.access"),
                                    (26, 5, "guide.access"), (27, 0, "guide.device"),
                                    (27, 2, "guide.device"), (27, 3, "guide.override"),
                                    (28, 0, "guide.override")] {
            let os = OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0)
            XCTAssertEqual(WindowControlPermissionText.nameKey(for: os), key)
            XCTAssertEqual(SetupGuide.supported(on: os), major >= 26)
            for language in languages {
                let table = try localizationTable(language: language, name: "Localizable")
                XCTAssertNotNil(table[key])
            }
        }
        XCTAssertEqual(L10n.text("guide.override", language: .japanese), "システムとアプリの保護の上書き")
        XCTAssertEqual(L10n.text("guide.open", language: .japanese), "システム設定を開く")
    }

    func testGuideNamesRunningEditionAndMatchesManagementLabel() {
        for language in AppLanguage.allCases {
            let management = L10n.text("settings.category.constraints", language: language)
            XCTAssertTrue(L10n.text("guide.presets", language: language).contains(management), language.rawValue)
            for key in ["guide.allow", "guide.add"] {
                for edition in ["Tabora", "Tabora Community"] {
                    let instruction = L10n.format(key, edition, language: language)
                    XCTAssertTrue(instruction.contains(edition), "\(language) \(key)")
                    XCTAssertFalse(instruction.contains("%@"))
                }
            }
        }
    }

    func testGuideUsesSettingsDisplayCoordinates() {
        for offset in [CGPoint.zero, CGPoint(x: -3440, y: -600), CGPoint(x: 1200, y: 1440)] {
            let area = CGRect(origin: offset, size: CGSize(width: 3440, height: 1400))
            let settings = CGRect(x: offset.x + 1248, y: offset.y + 380, width: 740, height: 625)
            let guide = SetupSystemPanel.guideFrame(beside: settings, area: area, width: 344)
            XCTAssertEqual(guide.minX, settings.maxX + 8)
            XCTAssertEqual(guide.maxY, settings.maxY)
            XCTAssertTrue(area.contains(guide))
        }
    }

    func testPermissionDescriptionsExistInEveryLanguage() throws {
        let expected = Set([
            "NSAccessibilityUsageDescription",
            "NSScreenCaptureUsageDescription"
        ])
        for language in languages {
            let table = try localizationTable(language: language, name: "InfoPlist")
            XCTAssertEqual(Set(table.keys), expected, language)
        }
    }

    func testNoJapaneseUserFacingLiteralsRemainInSwiftSources() throws {
        let sourceDirectory = projectRoot
            .appendingPathComponent("Sources/Tabora", isDirectory: true)
        let enumerator = FileManager.default.enumerator(
            at: sourceDirectory,
            includingPropertiesForKeys: nil
        )
        let japanese = try NSRegularExpression(
            pattern: "[ぁ-んァ-ヶ一-龠々ー]"
        )

        while let file = enumerator?.nextObject() as? URL {
            guard file.pathExtension == "swift" else { continue }
            let contents = try String(contentsOf: file, encoding: .utf8)
            let range = NSRange(contents.startIndex..., in: contents)
            XCTAssertNil(
                japanese.firstMatch(in: contents, range: range),
                file.lastPathComponent
            )
        }
    }

    private var projectRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func localizationTable(
        language: String,
        name: String
    ) throws -> [String: String] {
        let file = projectRoot
            .appendingPathComponent("Sources/Tabora/Resources")
            .appendingPathComponent("\(language).lproj")
            .appendingPathComponent("\(name).strings")
        let contents = try String(contentsOf: file, encoding: .utf8)
        let expression = try NSRegularExpression(
            pattern: #"(?m)^\s*"([^"]+)"\s*=\s*"(.*)";\s*$"#
        )
        let range = NSRange(contents.startIndex..., in: contents)
        var result: [String: String] = [:]
        let matches = expression.matches(in: contents, range: range)
        for match in matches {
            guard let keyRange = Range(match.range(at: 1), in: contents),
                  let valueRange = Range(match.range(at: 2), in: contents) else {
                continue
            }
            let key = String(contents[keyRange])
            XCTAssertNil(result[key], "Duplicate key: \(language): \(key)")
            result[key] = String(contents[valueRange])
        }
        XCTAssertEqual(
            matches.count,
            contents.split(separator: "\n").filter {
                $0.trimmingCharacters(in: .whitespaces).hasPrefix("\"")
            }.count,
            "Malformed .strings entry: \(file.path)"
        )
        return result
    }

    private static let placeholderExpression = try! NSRegularExpression(
        pattern: #"%(?:\d+\$)?(?:\.\d+)?[@df]"#
    )

    private func placeholders(in value: String) -> [String] {
        let range = NSRange(value.startIndex..., in: value)
        return Self.placeholderExpression.matches(in: value, range: range).compactMap {
            Range($0.range, in: value).map { String(value[$0]) }
        }
    }
}

extension LocalizationTests {
    func testPermissionGuideSeparatesUpgradesAndOSLayouts() throws {
        for (major, minor) in [(13, 6), (14, 5), (15, 0), (26, 0), (27, 2), (27, 3), (28, 0)] {
            let os = OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0)
            for upgrading in [true, false] {
                for control in [true, false] {
                    let plan = PermissionInstructions(control: control, upgrading: upgrading, version: os)
                    let scoped = control && (major > 27 || major == 27 && minor >= 3)
                    XCTAssertEqual(plan.steps.first, upgrading ? "upgrade.remove" : "guide.allow")
                    XCTAssertEqual(plan.steps.contains(plan.addKey), upgrading)
                    XCTAssertEqual(plan.steps.last, scoped ? "guide.target" : "guide.enable")
                    XCTAssertEqual(plan.scopeHint != nil, scoped)
                    XCTAssertEqual(plan.listHint != nil, !control && major >= 14)
                    XCTAssertEqual(plan.noteKey, control ? "guide.auth" : "guide.relaunch")
                    if !control {
                        XCTAssertEqual(plan.paneKey, major == 13 ? "guide.recordingLegacy" : "guide.recording")
                    }
                    for language in AppLanguage.allCases {
                        let keys = plan.steps + [plan.addKey, plan.noteKey, plan.paneKey]
                            + [plan.scopeHint, plan.listHint].compactMap { $0 }
                        for key in keys { XCTAssertNotEqual(L10n.text(key, language: language), key) }
                        let add = L10n.format(plan.addKey, "Tabora Community", language: language)
                        XCTAssertTrue(add.contains("Tabora Community"))
                        XCTAssertFalse(add.contains("%@"))
                    }
                }
            }
        }
    }
}
