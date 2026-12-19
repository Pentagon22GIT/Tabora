import AppKit
import XCTest
@testable import Tabora

final class GuideInputTests: XCTestCase {
    func testGuideTopicsPlaybackAndScroll() {
        XCTAssertEqual(GuideSection.allCases.flatMap(\.topics), GuideTopic.allCases)
        XCTAssertEqual(GuideSection.allCases, [.basics, .choices, .groups, .recovery])
        XCTAssertEqual(GuideSection.basics.topics, [.menu, .edgePlacement, .menuPlacement, .corner, .maximize, .detach])
        XCTAssertEqual(GuideSection.choices.topics, [.candidates, .keyboard, .tabSlots, .arrows, .option])
        let panel = CGRect(x: 112, y: 6, width: 106, height: 128)
        let cards = GuideCards(panel, count: 10)
        XCTAssertEqual(cards.layout.columns, 2)
        XCTAssertGreaterThan(cards.offsetForSelection(9), 0)
        let slot = panel.divided(atDistance: panel.height/2, from: .minYEdge).slice
        let split = GuideCards(slot, count: 4)
        XCTAssertTrue(slot.contains(split.rect(3)))
        for i in 0..<10 {
            XCTAssertTrue(panel.contains(cards.rect(i, offset: cards.offsetForSelection(i))))
        }
        for topic in GuideTopic.allCases {
            XCTAssertEqual(GuideDrawing.phase(6, topic: topic, reduced: false), 0)
            XCTAssertEqual(GuideDrawing.phase(1, topic: topic, reduced: true),
                           GuideDrawing.phase(5, topic: topic, reduced: true))
        }
    }

    func testMenuPlacementShowsCandidatesBelowThePlacedWindow() {
        let desktop = CGRect(x: 6, y: 23, width: 212, height: 111)
        let placed = SnapZone.topHalf.previewFrame(in: desktop)
        let candidates = SnapZone.bottomHalf.previewFrame(in: desktop)
        XCTAssertEqual(placed.minY, desktop.minY)
        XCTAssertEqual(placed.maxY, candidates.minY)
        XCTAssertEqual(candidates.maxY, desktop.maxY)
        let cards = GuideCards(candidates, count: 4)
        for index in 0..<4 { XCTAssertTrue(candidates.contains(cards.rect(index))) }
    }

    func testTabGuideCyclesInPlaceAndArrowsCarrySelection() {
        typealias Position = PickerGrid.Position
        let panel = CGRect(x: 112, y: 6, width: 106, height: 128)
        let (top, bottom) = panel.divided(atDistance: 64, from: .minYEdge)
        let expected: [Position?] = [nil, Position(region: 0, index: 0), Position(region: 0, index: 1),
                                     Position(region: 0, index: 0), Position(region: 0, index: 1)]
        let topic = GuideTopic.tabSlots
        XCTAssertEqual(topic.presses.map { topic.keys[$0.key] }, ["Tab", "Tab", "Tab", "⇧ Tab"])
        for (step, selection) in expected.enumerated() {
            XCTAssertEqual(topic.slotSelection(after: step, upper: GuideCards(top, count: 2),
                                               lower: GuideCards(bottom, count: 2)), selection)
        }
        XCTAssertEqual(GuideTopic.arrows.presses.map { GuideTopic.arrows.keys[$0.key] }, ["Tab", "Tab", "↓", "↑"])
        for (step, region) in [(2, 0), (3, 1), (4, 0)] {
            XCTAssertEqual(GuideTopic.arrows.slotSelection(after: step, upper: GuideCards(top, count: 4),
                                                          lower: GuideCards(bottom, count: 4)), Position(region: region, index: 1))
        }
    }

    func testUnmodifiedInputRequiresTabAndRespectsModifiers() {
        func key(_ code: Int, _ modifiers: CGEventFlags = [], active: Bool = false) -> PickerKey? {
            PickerKey.resolve(code: code, flags: modifiers, selecting: active, conflicts: false)
        }
        XCTAssertEqual(key(48), .next)
        XCTAssertEqual(key(48, .maskShift), .previous)
        XCTAssertNil(PickerKey.resolve(code: 48, flags: .maskShift, selecting: true, conflicts: true))
        for code in [36, 76, 123, 124, 125, 126] {
            XCTAssertNil(key(code))
            XCTAssertNotNil(key(code, active: true))
            XCTAssertNil(key(code, .maskShift, active: true))
        }
        for flag in [CGEventFlags.maskCommand, .maskAlternate, .maskControl] {
            for code in [48, 53, 36, 123] { XCTAssertNil(key(code, flag, active: true)) }
        }
        XCTAssertEqual(key(125, [.maskSecondaryFn, .maskNumericPad], active: true), .down)
        XCTAssertEqual(key(53), .cancel)
        XCTAssertNil(key(0, active: true))
    }

    func testPairedKeyEventsNeverPostToTheSystem() throws {
        let sequence = PickerKeySequence()
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 48, keyDown: true))
        event.flags = []
        var handled = 0
        let accept: (Int, CGEventFlags, pid_t) -> Bool = { code, _, _ in
            handled += 1
            return code == 48
        }
        XCTAssertFalse(sequence.consume(.keyDown, event, secure: true, handle: accept))
        XCTAssertFalse(sequence.consume(.keyUp, event, secure: false, handle: accept))
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        XCTAssertFalse(sequence.consume(.keyDown, event, secure: false, handle: accept))
        XCTAssertEqual(handled, 0)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
        XCTAssertTrue(sequence.consume(.keyDown, event, secure: false, handle: accept))
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        XCTAssertTrue(sequence.consume(.keyDown, event, secure: false, handle: accept))
        sequence.retirePresses()
        XCTAssertTrue(sequence.consume(.keyDown, event, secure: false, handle: accept))
        XCTAssertEqual(handled, 2)
        XCTAssertTrue(sequence.consume(.keyDown, event, secure: false, handle: nil))
        XCTAssertTrue(sequence.consume(.keyUp, event, secure: false, handle: nil))
        XCTAssertFalse(sequence.consume(.keyUp, event, secure: false, handle: nil))
        XCTAssertEqual(handled, 2)
        XCTAssertTrue(sequence.held.isEmpty)
    }

    func testHeldTabCannotLeakARepeatOrResumeAfterLosingInput() throws {
        for (flags, secure) in [(CGEventFlags.maskCommand, false), (.maskAlternate, false), ([], true)] {
            let sequence = PickerKeySequence()
            let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 48, keyDown: true))
            var moves = 0
            let handle: (Int, CGEventFlags, pid_t) -> Bool = { code, flags, _ in
                guard PickerKey.resolve(code: code, flags: flags, selecting: true, conflicts: false) != nil else { return false }
                moves += 1
                return true
            }
            event.flags = []
            XCTAssertTrue(sequence.consume(.keyDown, event, secure: false, handle: handle))
            event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
            event.flags = flags
            XCTAssertTrue(sequence.consume(.keyDown, event, secure: secure, handle: handle))
            event.flags = []
            XCTAssertTrue(sequence.consume(.keyDown, event, secure: false, handle: handle))
            XCTAssertTrue(sequence.consume(.keyUp, event, secure: false, handle: handle))
            XCTAssertEqual(moves, 1)
            event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
            event.flags = .maskCommand
            XCTAssertFalse(sequence.consume(.keyDown, event, secure: false, handle: handle))
            XCTAssertFalse(sequence.consume(.keyUp, event, secure: false, handle: handle))
        }
    }

    func testSingleSlotArrowsPreserveSelectionAndTabCycles() {
        let grids = [PickerGrid(zone: .bottomRight, count: 5)]
        func index(_ key: PickerKey, _ i: Int) -> Int? {
            PickerGrid.move(key, from: .init(region: 0, index: i), in: grids)?.index
        }
        for key in [PickerKey.up, .down, .left, .right] {
            for i in 0..<5 { XCTAssertEqual(index(key, i), i) }
        }
        XCTAssertEqual(index(.next, 4), 0)
        XCTAssertEqual(index(.previous, 0), 4)
        XCTAssertEqual(GuideTopic.keyboard.keys, ["Tab", "⇧ Tab", "↩"])
        XCTAssertNil(index(.next, 5))
        XCTAssertNil(index(.right, -1))
        XCTAssertNil(PickerGrid.move(.down, from: nil, in: grids))
        XCTAssertNil(PickerGrid.move(.next, from: nil, in: []))
        XCTAssertNil(PickerGrid.move(.previous, from: .init(region: 1, index: 0), in: grids))
    }

    func testEveryVacancyPatternIsReachableWithLocalTabAndRelativeArrows() throws {
        let layouts: [[SnapZone]] = [
            [.topLeft, .topRight, .bottomLeft, .bottomRight],
            [.leftHalf, .topRight, .bottomRight], [.topLeft, .rightHalf, .bottomLeft],
            [.topHalf, .bottomLeft, .bottomRight], [.topLeft, .topRight, .bottomHalf],
            [.leftHalf, .rightHalf], [.topHalf, .bottomHalf]
        ]
        for layout in layouts {
            for mask in 1..<(1 << layout.count) {
                let expected = layout.indices.filter { mask & (1 << $0) != 0 }.map { layout[$0] }
                let zones = expected.reversed().sorted(by: PickerGrid.precedes)
                XCTAssertEqual(zones, expected)
                let grids = zones.enumerated().map { PickerGrid(zone: $1, count: 5 - $0) }
                XCTAssertEqual(PickerGrid.move(.next, from: nil, in: grids), .init(region: 0, index: 0))
                XCTAssertEqual(PickerGrid.move(.previous, from: nil, in: grids), .init(region: 0, index: 4))
                for r in grids.indices {
                    let last = grids[r].count - 1
                    let start = PickerGrid.Position(region: r, index: 0)
                    let end = PickerGrid.Position(region: r, index: last)
                    XCTAssertEqual(PickerGrid.move(.previous, from: start, in: grids), end)
                    XCTAssertEqual(PickerGrid.move(.next, from: end, in: grids), start)
                    var reachable = Set([r])
                    var queue = [r]
                    while let current = queue.popLast() {
                        for key in [PickerKey.up, .down, .left, .right] {
                            let next = try XCTUnwrap(PickerGrid.move(key, from: .init(region: current, index: 0), in: grids))
                            if reachable.insert(next.region).inserted { queue.append(next.region) }
                        }
                    }
                    XCTAssertEqual(reachable, Set(grids.indices), "Unreachable from \(zones[r]) in \(zones)")
                }
            }
        }
    }

    func testDirectionPrefersSharedEdgeThenDiagonalAndNeverWraps() {
        func target(_ zones: [SnapZone], _ r: Int, _ key: PickerKey) -> SnapZone? {
            let grids = zones.map { PickerGrid(zone: $0, count: 9) }
            let next = PickerGrid.move(key, from: .init(region: r, index: 1), in: grids) { _ in 6 }
            XCTAssertEqual(next?.index, next?.region == r ? 1 : 6)
            return next.map { zones[$0.region] }
        }
        let diagonal: [SnapZone] = [.topRight, .bottomLeft]
        XCTAssertEqual(target(diagonal, 0, .left), .bottomLeft)
        XCTAssertEqual(target(diagonal, 0, .down), .bottomLeft)
        XCTAssertEqual(target(diagonal, 0, .right), .topRight)
        XCTAssertEqual(target(diagonal, 1, .up), .topRight)
        XCTAssertEqual(target(diagonal, 1, .right), .topRight)
        let three: [SnapZone] = [.topRight, .bottomLeft, .bottomRight]
        XCTAssertEqual(target(three, 0, .down), .bottomRight)
        XCTAssertEqual(target(three, 1, .right), .bottomRight)
        XCTAssertEqual(target(three, 2, .up), .topRight)
        XCTAssertEqual(target(three, 2, .left), .bottomLeft)
        XCTAssertEqual(target([.leftHalf, .topRight, .bottomRight], 0, .right), .topRight)
        XCTAssertEqual(target([.topRight, .bottomRight], 0, .left), .topRight)
    }

    func testBuild8ExcludedRecordSurvivesReactivationAndResave() throws {
        // Encoded with v1.0.1's AppConstraintRecord, before disabledInputs existed.
        let json = """
        {"schemaVersion":1,"records":[{
          "bounds":["maxWidth",{"unknown":{}},"maxHeight",{"unknown":{}},"minWidth",
            {"known":{"_0":{"confirmedAt":"2026-12-19T00:00:00Z","source":"explicitMeasurement","value":480}}},
            "minHeight",{"unknown":{}}],
          "candidateConflictBounds":[],"displayName":"Legacy","dormant":true,
          "identity":{"bundleIdentifier":"test.Legacy","kind":"nativeApplication","signingRequirement":"test"},
          "snapExcluded":true,"updatedAt":"2026-12-19T00:00:00Z","verificationRequiredBounds":[]
        }]}
        """
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        try Data(json.utf8).write(to: file)
        let id = AppConstraintIdentity(kind: .nativeApplication, bundleIdentifier: "test.Legacy", signingRequirement: "test")
        func read() -> AppConstraintRegistry { AppConstraintRegistry(store: ConstraintStore(fileURL: file)) }
        let store = read()
        XCTAssertEqual(store.excludedIdentities, [id])
        XCTAssertEqual(try Data(contentsOf: file), Data(json.utf8))
        store.markObservedPresent(identity: id, displayName: "Reopened")
        try store.setDisabled(true, input: .drag, for: id)
        let reopened = read()
        let record = try XCTUnwrap(reopened.record(for: id))
        XCTAssertFalse(record.dormant)
        XCTAssertNil(record.disabledInputs)
        let inputs: [SnapInput] = [.gesture, .drag, .shortcut, .menu, .assist]
        XCTAssertTrue(inputs.allSatisfy(record.excludes))
        XCTAssertEqual(reopened.limits(for: id).minWidth, 480)
        try reopened.setExcluded(false, for: id)
        let enabled = read()
        XCTAssertTrue(enabled.excludedIdentities.isEmpty)
        XCTAssertFalse(inputs.contains(where: try XCTUnwrap(enabled.record(for: id)).excludes))
        XCTAssertEqual(enabled.limits(for: id).minWidth, 480)
    }

    func testInputExclusionsAndStorage() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        let id = AppConstraintIdentity(kind: .nativeApplication, bundleIdentifier: "test.App", signingRequirement: "test")
        func read() -> AppConstraintRegistry { AppConstraintRegistry(store: ConstraintStore(fileURL: file)) }
        let store = read()
        try store.registerApp(identity: id, displayName: "Example")
        XCTAssertNil(read().record(for: id)?.disabledInputs)
        store.applyExplicitMeasurement([.minWidth: 420], identity: id, displayName: "Example")
        for mask in 0..<8 {
            for (i, route) in SnapRestriction.allCases.enumerated() {
                try store.setDisabled(mask & (1 << i) != 0, input: route, for: id)
            }
            for off in [true, false] {
                try store.setExcluded(off, for: id)
                let loaded = read()
                let record = try XCTUnwrap(loaded.record(for: id))
                XCTAssertEqual(loaded.limits(for: id).minWidth, 420)
                for (i, input) in [SnapInput.gesture, .drag, .shortcut, .assist, .menu].enumerated() {
                    XCTAssertEqual(record.excludes(input), off || mask & (1 << i) != 0)
                }
            }
        }
        try store.clearSizes(for: id)
        XCTAssertEqual(read().record(for: id)?.disabledInputs, Set(SnapRestriction.allCases))
        try store.deleteApps([id])
        XCTAssertTrue(read().restrictedInputs.isEmpty)
    }
}
