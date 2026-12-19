import AppKit
import Carbon

enum PickerKey: Equatable {
    case next, previous, left, right, up, down, confirm, cancel

    static func resolve(code: Int, flags: CGEventFlags, selecting: Bool, conflicts: Bool) -> Self? {
        guard !conflicts, flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskHelp]).isEmpty else { return nil }
        if code == kVK_Tab && !flags.contains(.maskSecondaryFn) {
            return flags.contains(.maskShift) ? .previous : .next
        }
        guard !flags.contains(.maskShift) else { return nil }
        if code == kVK_Escape { return .cancel }
        guard selecting else { return nil }
        switch code {
        case kVK_LeftArrow: return .left
        case kVK_RightArrow: return .right
        case kVK_UpArrow: return .up
        case kVK_DownArrow: return .down
        case kVK_Return, kVK_ANSI_KeypadEnter: return .confirm
        default: return nil
        }
    }
}

struct PickerGrid {
    struct Position: Equatable {
        let region: Int
        let index: Int
    }

    let zone: SnapZone
    let count: Int

    // Logical cells avoid pixel rounding, unequal ratios and staggered dividers.
    // Cocoa Y increases upwards. Only zones with selectable cards enter the grid.
    static func cells(_ zone: SnapZone) -> CGRect {
        zone.frame(in: CGRect(x: 0, y: 0, width: 2, height: 2))
    }

    static func precedes(_ lhs: SnapZone, _ rhs: SnapZone) -> Bool {
        let a = cells(lhs), b = cells(rhs)
        if a.maxY != b.maxY { return a.maxY > b.maxY }
        if a.minX != b.minX { return a.minX < b.minX }
        return lhs.rawValue < rhs.rawValue
    }

    // Grids are sorted by precedes. Match the selected window only on a region change.
    static func move(_ key: PickerKey, from current: Position?, in grids: [Self],
                     matchingIndex: (Int) -> Int? = { _ in nil }) -> Position? {
        guard !grids.isEmpty, grids.allSatisfy({ $0.count > 0 }) else { return nil }
        guard let current else {
            guard key == .next || key == .previous else { return nil }
            return Position(region: 0, index: key == .next ? 0 : grids[0].count - 1)
        }
        guard grids.indices.contains(current.region) else { return nil }
        let grid = grids[current.region]
        let i = current.index
        guard (0..<grid.count).contains(i) else { return nil }
        if key == .next || key == .previous {
            let delta = key == .next ? 1 : -1
            return Position(region: current.region, index: (i + delta + grid.count) % grid.count)
        }
        guard key != .confirm, key != .cancel else { return nil }
        // Arrows always target another slot, never a card within this slot.
        // Prefer a shared side. If only a diagonal remains, either component
        // direction reaches it. Ties follow the same order as initial focus.
        let source = cells(grid.zone)
        var diagonal: Int?
        var adjacent: Int?
        for r in grids.indices where r != current.region {
            let target = cells(grids[r].zone)
            let overlapsX = min(source.maxX, target.maxX) > max(source.minX, target.minX)
            let overlapsY = min(source.maxY, target.maxY) > max(source.minY, target.minY)
            let aligned: Bool
            switch key {
            case .left where target.maxX <= source.minX,
                 .right where target.minX >= source.maxX: aligned = overlapsY
            case .up where target.minY >= source.maxY,
                 .down where target.maxY <= source.minY: aligned = overlapsX
            default: continue
            }
            if aligned { adjacent = r; break }
            if diagonal == nil { diagonal = r }
        }
        guard let r = adjacent ?? diagonal else { return current }
        let match = matchingIndex(r) ?? 0
        return Position(region: r, index: (0..<grids[r].count).contains(match) ? match : 0)
    }
}

/// Pair only consumed presses with releases, even when confirmation closes the panel.
final class PickerKeySequence {
    private(set) var held = Set<Int>()
    private var retired = Set<Int>()

    // An old key-up still belongs to us. Autorepeat must not start selection
    // on a newly presented set of cards.
    func retirePresses() { retired = held }

    func consume(_ type: CGEventType, _ event: CGEvent, secure: Bool,
                 handle: ((Int, CGEventFlags, pid_t) -> Bool)?) -> Bool {
        let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
        if type == .keyUp {
            retired.remove(code)
            return held.remove(code) != nil
        }
        guard type == .keyDown else { return false }
        let repeating = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if repeating {
            guard held.contains(code) else { return false }
            if retired.contains(code) || [kVK_Return, kVK_ANSI_KeypadEnter, kVK_Escape].contains(code) { return true }
            // A repeat cannot be handed to an app that never got the down.
            // Stop moving until a fresh press, even if the modifiers change back.
            guard !secure, handle != nil else { retired.insert(code); return true }
        } else {
            held.remove(code)
            retired.remove(code)
        }
        guard !secure, let handle else { return false }
        let pid = pid_t(clamping: event.getIntegerValueField(.eventTargetUnixProcessID))
        let owned = handle(code, event.flags, pid)
        if repeating && !owned { retired.insert(code); return true }
        if owned { held.insert(code) }
        return owned
    }
}

/// Exists only while an Assist surface owns the input. Never reads text or posts replacement events.
final class PickerKeyMonitor {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var handle: ((Int, CGEventFlags, pid_t) -> Bool)?
    private var onInterruption: (() -> Void)?
    private var sequence = PickerKeySequence()
    private var drain: DispatchWorkItem?

    func begin(onInterruption: @escaping () -> Void, _ handler: @escaping (Int, CGEventFlags, pid_t) -> Bool) {
        drain?.cancel()
        drain = nil
        handle = handler
        self.onInterruption = onInterruption
        guard tap == nil else { return }
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: CGEventMask(mask), callback: { _, type, event, raw in
                guard let raw else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<PickerKeyMonitor>.fromOpaque(raw).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    monitor.interrupt()
                } else if monitor.consume(type, event) { return nil }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { interrupt(); return }
        guard let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
            CFMachPortInvalidate(port)
            interrupt()
            return
        }
        tap = port
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    private func consume(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let owned = sequence.consume(type, event, secure: IsSecureEventInputEnabled(), handle: handle)
        if handle == nil {
            if sequence.held.isEmpty { stop() }
            else if owned && type == .keyDown {
                drain?.cancel()
                drain = nil
                end()
            }
        }
        return owned
    }

    func end() {
        sequence.retirePresses()
        handle = nil
        onInterruption = nil
        guard !sequence.held.isEmpty else { stop(); return }
        // Drain only already-consumed releases. A lost key-up must not leave a tap behind.
        guard drain == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.stop() }
        drain = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    private func interrupt() {
        let notify = onInterruption
        stop()
        notify?()
    }

    private func stop() {
        drain?.cancel()
        drain = nil
        handle = nil
        onInterruption = nil
        sequence = PickerKeySequence()
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
    }
    deinit { stop() }
}
