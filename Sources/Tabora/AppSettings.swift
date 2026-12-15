import Carbon
import AppKit
import ServiceManagement

struct ShortcutBinding: Codable, Equatable {
    let keyCode: UInt32
    let modifiers: UInt32

    var displayText: String {
        var text = ""
        let flags = NSEvent.ModifierFlags(rawValue: UInt(modifiers))
        if flags.contains(.control) { text += "⌃" }
        if flags.contains(.option) { text += "⌥" }
        if flags.contains(.shift) { text += "⇧" }
        if flags.contains(.command) { text += "⌘" }
        guard let code = UInt16(exactly: keyCode) else {
            return text + L10n.format("key.unknown", Int(keyCode))
        }
        text += keyName(for: code)
        return text
    }

    var menuKeyEquivalent: String? {
        guard let code = UInt16(exactly: keyCode) else { return nil }
        let special: [UInt16: UInt32] = [36: 13, 48: 9, 49: 32, 51: 8, 53: 27, 71: 0xf739,
            76: 3, 114: 0xf746, 115: 0xf729, 116: 0xf72c, 117: 0xf728, 119: 0xf72b,
            121: 0xf72d, 123: 0xf702, 124: 0xf703, 125: 0xf701, 126: 0xf700]
        if let value = special[code], let scalar = UnicodeScalar(value) { return String(scalar) }
        let name = keyName(for: code)
        if name.first == "F", let number = UInt32(name.dropFirst()), (1...19).contains(number),
           let scalar = UnicodeScalar(0xf703 + number) { return String(scalar) }
        return name.count == 1 ? name.lowercased() : nil
    }

    private func keyName(for code: UInt16) -> String {
        let names: [UInt16: String] = [
            36: "↩", 48: "⇥", 49: L10n.text("key.space"), 51: "⌫", 53: "⎋",
            123: "←", 124: "→", 125: "↓", 126: "↑"
        ]
        if let name = names[code] { return name }
        let functionKeys: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
        if let index = functionKeys.firstIndex(of: code) { return "F" + String(index + 1) }
        let navigation: [UInt16: String] = [71: "⌧", 76: "⌤", 102: L10n.text("key.eisu"), 104: L10n.text("key.kana"), 114: "Help", 115: "↖", 116: "⇞", 117: "⌦", 119: "↘", 121: "⇟"]
        if let name = navigation[code] { return name }
        let source = TISCopyCurrentKeyboardLayoutInputSource().takeRetainedValue()
        guard let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return L10n.format("key.unknown", Int(code))
        }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        let layout = UnsafeRawPointer(CFDataGetBytePtr(data)!).assumingMemoryBound(to: UCKeyboardLayout.self)
        var state: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), 0,
                                    UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                    &state, characters.count, &length, &characters)
        guard status == noErr, length > 0 else { return L10n.format("key.unknown", Int(code)) }
        return String(decoding: characters.prefix(length), as: UTF16.self).uppercased()
    }
}

enum ShortcutAction: String, CaseIterable, Codable {
    case leftHalf, rightHalf, topHalf, bottomHalf
    case topLeft, topRight, bottomLeft, bottomRight
    case maximize, restoreLast, toggleSplitLock

    var title: String {
        if self == .toggleSplitLock { return L10n.text("command.split_lock") }
        if self == .restoreLast { return L10n.text("command.restore_last") }
        return SnapZone(rawValue: rawValue)?.displayName ?? rawValue
    }

    var zone: SnapZone? { SnapZone(rawValue: rawValue) }
}

enum LinkedResizeDisplayMode: String, CaseIterable, Codable {
    case lightweight
    case mainOnly
    case allWindows

    var resizesMainWindowLive: Bool {
        self != .lightweight
    }

    var resizesLinkedWindowsLive: Bool {
        self == .allWindows
    }
}

enum LinkedResizePresentationStyle: String, CaseIterable, Codable {
    case mac
    case windows
    case combined

    var showsCenterControl: Bool {
        self != .windows
    }

    var showsSharedBoundary: Bool {
        self != .mac
    }
}

// Keep OS calls at the edge so settings, setup and removal share one policy.
protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

enum LoginItem {
    enum Failure: Error { case unknownStatus }

    static func setEnabled(_ enabled: Bool, service: LoginItemService = SMAppService.mainApp) throws {
        switch service.status {
        case .notRegistered, .notFound:
            // Manual removal can leave no service record at all.
            if enabled { try service.register() }
        case .enabled, .requiresApproval:
            // A pending registration still exists. Never register it twice.
            guard !enabled else { return }
            do {
                try service.unregister()
            } catch {
                // The user may have removed it in System Settings since the first read.
                switch service.status {
                case .notRegistered, .notFound: return
                default: throw error
                }
            }
        @unknown default:
            throw Failure.unknownStatus
        }
    }
}

final class AppSettings {
    static let shared = AppSettings()
    static let didChangeNotification = Notification.Name("TaboraSettingsDidChange")

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private let shortcutsKey = "shortcutBindings"
    private let edgeThresholdKey = "snapEdgeThreshold"
    private let cornerBandKey = "snapCornerBand"
    private let restoreSizeOnMoveKey = "restoreSnappedWindowSizeOnMove"
    private let linkedResizeEnabledKey = "linkedResizeEnabled"
    private let linkedResizeDisplayModeKey = "linkedResizeDisplayMode"
    // Keep the established setting key so the interaction style remains stable within this product domain.
    private let linkedResizePresentationStyleKey = "linkedResizeInteractionStyle"
    private let raiseConnectedWindowsOnClickKey = "raiseConnectedWindowsOnClick"
    // Preserve the established experimental cursor key within the Tabora settings domain.
    private let resizeCursorAdornmentEnabledKey = "experimentalResizeCursorEnabled"
    private let resizeCursorAdornmentDistanceKey = "resizeCursorAdornmentDistance"
    private let sideDwellExpansionEnabledKey = "sideDwellExpansionEnabled"
    private let sideDwellDurationKey = "sideDwellDuration"
    private let windowPreviewsEnabledKey = "windowPreviewsEnabled"
    private let missionControlPreviewMemoryLimitKey =
        "missionControlPreviewMemoryLimitMiB"
    private let constraintRecordingPromptsEnabledKey =
        "constraintRecordingPromptsEnabled"
    private let missionControlLatestPreviewEnabledKey =
        "experimentalMissionControlLatestPreviewEnabled"
    // Preserve the existing preference when promoting Assist to General.
    private let assistLayoutSwitchingEnabledKey =
        "experimentalAssistLayoutSwitchingEnabled"
    private let missionControlGroupMigrationEnabledKey =
        "experimentalMissionControlGroupMigrationEnabled"

    static let defaultEdgeThreshold: Double = 26
    static let defaultCornerBand: Double = 120
    static let defaultSideDwellDuration: Double = 2
    static let defaultLinkedResizeDisplayMode: LinkedResizeDisplayMode = .lightweight
    static let defaultLinkedResizePresentationStyle: LinkedResizePresentationStyle = .combined
    static let defaultRaiseConnectedWindowsOnClick = false
    static let defaultResizeCursorAdornmentEnabled = true
    // Keep 8 pt as both the visual default and the slider midpoint. This gives
    // equal room to tighten or loosen the cursor clearance without silently
    // changing the glyph size.
    static let defaultResizeCursorAdornmentDistance: Double = 8
    static let resizeCursorAdornmentDistanceRange = 4.0...12.0
    static let defaultMissionControlPreviewMemoryLimitMiB = 32
    static let missionControlPreviewMemoryLimitRange = 16...128
    static let missionControlPreviewMemoryLimitStep = 16
    static let defaultMissionControlLatestPreviewEnabled = false
    static let defaultAssistLayoutSwitchingEnabled = true
    static let defaultMissionControlGroupMigrationEnabled = false

    static func normalizedResizeCursorAdornmentDistance(_ value: Double) -> Double {
        normalizedFiniteValue(
            value,
            range: resizeCursorAdornmentDistanceRange,
            fallback: defaultResizeCursorAdornmentDistance
        )
    }

    static func normalizedEdgeThreshold(_ value: Double) -> Double {
        normalizedFiniteValue(
            value,
            range: edgeThresholdRange,
            fallback: defaultEdgeThreshold
        )
    }

    static func normalizedCornerBand(_ value: Double) -> Double {
        normalizedFiniteValue(
            value,
            range: cornerBandRange,
            fallback: defaultCornerBand
        )
    }

    static func normalizedSideDwellDuration(_ value: Double) -> Double {
        normalizedFiniteValue(
            value,
            range: sideDwellDurationRange,
            fallback: defaultSideDwellDuration
        )
    }

    static func normalizedMissionControlPreviewMemoryLimitMiB(
        _ value: Int
    ) -> Int {
        let clamped = min(
            max(value, missionControlPreviewMemoryLimitRange.lowerBound),
            missionControlPreviewMemoryLimitRange.upperBound
        )
        let step = missionControlPreviewMemoryLimitStep
        return Int((Double(clamped) / Double(step)).rounded()) * step
    }

    static func missionControlPreviewMemoryByteLimit(_ value: Int) -> Int {
        normalizedMissionControlPreviewMemoryLimitMiB(value) * 1024 * 1024
    }

    static func missionControlPreviewTotalMemoryLimitMiB(_ value: Int) -> Int {
        normalizedMissionControlPreviewMemoryLimitMiB(value) * 2
    }
    static let edgeThresholdRange: ClosedRange<Double> = 8...80
    static let cornerBandRange: ClosedRange<Double> = 60...300
    static let sideDwellDurationRange: ClosedRange<Double> = 0.5...5

    private static func normalizedFiniteValue(
        _ value: Double,
        range: ClosedRange<Double>,
        fallback: Double
    ) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    static let splitRatioPrefix = "splitRatio."

    func splitRatio(for key: String) -> DefaultSplitRatio {
        let values = defaults.dictionary(forKey: Self.splitRatioPrefix + key) as? [String: Int] ?? [:]
        func percent(_ axis: String) -> Int {
            guard let value = values[axis], (1...99).contains(value) else { return 50 }
            return value
        }
        return DefaultSplitRatio(left: percent("left"), top: percent("top"))
    }

    func setSplitRatio(_ ratio: DefaultSplitRatio, for key: String) {
        guard (1...99).contains(ratio.left), (1...99).contains(ratio.top) else { return }
        defaults.set(["left": ratio.left, "top": ratio.top], forKey: Self.splitRatioPrefix + key)
    }

    static let gestureDidChange = Notification.Name("TaboraGestureSnapDidChange")

    var splitLockEnabled: Bool {
        get { defaults.bool(forKey: "splitLockEnabled") }
        set {
            guard newValue != splitLockEnabled else { return }
            defaults.set(newValue, forKey: "splitLockEnabled")
            NotificationCenter.default.post(name: Self.gestureDidChange, object: self)
        }
    }

    var gestureReassignmentEnabled: Bool {
        get { defaults.bool(forKey: "gestureReassignmentEnabled") }
        set {
            guard newValue != gestureReassignmentEnabled else { return }
            defaults.set(newValue, forKey: "gestureReassignmentEnabled")
            NotificationCenter.default.post(name: Self.gestureDidChange, object: self)
        }
    }


    var groupSubdivisionEnabled: Bool {
        get { defaults.object(forKey: "groupSubdivisionEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "groupSubdivisionEnabled") }
    }

    var occupiedReplacementEnabled: Bool {
        get { defaults.bool(forKey: "occupiedReplacementEnabled") }
        set { defaults.set(newValue, forKey: "occupiedReplacementEnabled") }
    }

    var maximizeOnUpwardGesture: Bool {
        get { defaults.bool(forKey: "maximizeOnUpwardGesture") }
        set { defaults.set(newValue, forKey: "maximizeOnUpwardGesture") }
    }

    func gestureDestination(for direction: SnapZone) -> SnapZone? {
        guard gestureSnapEnabled else { return nil }
        return direction == .topHalf && maximizeOnUpwardGesture ? .maximize : direction
    }

    var gestureSnapEnabled: Bool {
        get { defaults.bool(forKey: "gestureSnapEnabled") }
        set {
            defaults.set(newValue, forKey: "gestureSnapEnabled")
            NotificationCenter.default.post(name: Self.gestureDidChange, object: self)
        }
    }

    var constraintRecordingPromptsEnabled: Bool {
        get {
            guard defaults.object(
                forKey: constraintRecordingPromptsEnabledKey
            ) != nil else { return true }
            return defaults.bool(forKey: constraintRecordingPromptsEnabledKey)
        }
        set {
            defaults.set(newValue, forKey: constraintRecordingPromptsEnabledKey)
            notify()
        }
    }

    var windowPreviewsEnabled: Bool {
        get {
            guard defaults.object(forKey: windowPreviewsEnabledKey) != nil else {
                return false
            }
            return defaults.bool(forKey: windowPreviewsEnabledKey)
        }
        set {
            defaults.set(newValue, forKey: windowPreviewsEnabledKey)
            notify()
        }
    }

    var missionControlLatestPreviewEnabled: Bool {
        get {
            guard defaults.object(
                forKey: missionControlLatestPreviewEnabledKey
            ) != nil else {
                return Self.defaultMissionControlLatestPreviewEnabled
            }
            return defaults.bool(forKey: missionControlLatestPreviewEnabledKey)
        }
        set {
            defaults.set(newValue, forKey: missionControlLatestPreviewEnabledKey)
            notify()
        }
    }

    func initializeAssistPreference(newInstallation: Bool) {
        guard defaults.object(forKey: assistLayoutSwitchingEnabledKey) == nil else { return }
        defaults.set(newInstallation && Self.defaultAssistLayoutSwitchingEnabled, forKey: assistLayoutSwitchingEnabledKey)
    }

    var assistLayoutSwitchingEnabled: Bool {
        get {
            guard defaults.object(
                forKey: assistLayoutSwitchingEnabledKey
            ) != nil else {
                return Self.defaultAssistLayoutSwitchingEnabled
            }
            return defaults.bool(forKey: assistLayoutSwitchingEnabledKey)
        }
        set {
            defaults.set(newValue, forKey: assistLayoutSwitchingEnabledKey)
            notify()
        }
    }

    var missionControlGroupMigrationEnabled: Bool {
        get {
            guard defaults.object(
                forKey: missionControlGroupMigrationEnabledKey
            ) != nil else {
                return Self.defaultMissionControlGroupMigrationEnabled
            }
            return defaults.bool(
                forKey: missionControlGroupMigrationEnabledKey
            )
        }
        set {
            defaults.set(
                newValue,
                forKey: missionControlGroupMigrationEnabledKey
            )
            notify()
        }
    }

    var missionControlPreviewMemoryLimitMiB: Int {
        get {
            guard defaults.object(
                forKey: missionControlPreviewMemoryLimitKey
            ) != nil else {
                return Self.defaultMissionControlPreviewMemoryLimitMiB
            }
            return Self.normalizedMissionControlPreviewMemoryLimitMiB(
                defaults.integer(forKey: missionControlPreviewMemoryLimitKey)
            )
        }
        set {
            defaults.set(
                Self.normalizedMissionControlPreviewMemoryLimitMiB(newValue),
                forKey: missionControlPreviewMemoryLimitKey
            )
            notify()
        }
    }

    var restoreSnappedWindowSizeOnMove: Bool {
        get {
            guard defaults.object(forKey: restoreSizeOnMoveKey) != nil else {
                return true
            }
            return defaults.bool(forKey: restoreSizeOnMoveKey)
        }
        set {
            defaults.set(newValue, forKey: restoreSizeOnMoveKey)
            notify()
        }
    }

    var linkedResizeEnabled: Bool {
        get {
            guard defaults.object(forKey: linkedResizeEnabledKey) != nil else {
                return true
            }
            return defaults.bool(forKey: linkedResizeEnabledKey)
        }
        set {
            defaults.set(newValue, forKey: linkedResizeEnabledKey)
            notify()
        }
    }

    var linkedResizeDisplayMode: LinkedResizeDisplayMode {
        get {
            guard let rawValue = defaults.string(forKey: linkedResizeDisplayModeKey),
                  let mode = LinkedResizeDisplayMode(rawValue: rawValue) else {
                return Self.defaultLinkedResizeDisplayMode
            }
            return mode
        }
        set {
            defaults.set(newValue.rawValue, forKey: linkedResizeDisplayModeKey)
            notify()
        }
    }

    var linkedResizePresentationStyle: LinkedResizePresentationStyle {
        get {
            guard let rawValue = defaults.string(
                forKey: linkedResizePresentationStyleKey
            ), let style = LinkedResizePresentationStyle(rawValue: rawValue) else {
                return Self.defaultLinkedResizePresentationStyle
            }
            return style
        }
        set {
            defaults.set(
                newValue.rawValue,
                forKey: linkedResizePresentationStyleKey
            )
            notify()
        }
    }

    var raiseConnectedWindowsOnClick: Bool {
        get {
            guard defaults.object(forKey: raiseConnectedWindowsOnClickKey) != nil else {
                return Self.defaultRaiseConnectedWindowsOnClick
            }
            return defaults.bool(forKey: raiseConnectedWindowsOnClickKey)
        }
        set {
            defaults.set(newValue, forKey: raiseConnectedWindowsOnClickKey)
            notify()
        }
    }

    var resizeCursorAdornmentEnabled: Bool {
        get {
            guard defaults.object(
                forKey: resizeCursorAdornmentEnabledKey
            ) != nil else {
                return Self.defaultResizeCursorAdornmentEnabled
            }
            return defaults.bool(forKey: resizeCursorAdornmentEnabledKey)
        }
        set {
            defaults.set(
                newValue,
                forKey: resizeCursorAdornmentEnabledKey
            )
            notify()
        }
    }

    var resizeCursorAdornmentDistance: Double {
        get {
            guard defaults.object(forKey: resizeCursorAdornmentDistanceKey) != nil else {
                // The retired scale preference controlled glyph size, not spacing.
                // Do not reinterpret it as points and unexpectedly move the marks.
                return Self.defaultResizeCursorAdornmentDistance
            }
            return Self.normalizedResizeCursorAdornmentDistance(
                defaults.double(forKey: resizeCursorAdornmentDistanceKey)
            )
        }
        set {
            defaults.set(
                Self.normalizedResizeCursorAdornmentDistance(newValue),
                forKey: resizeCursorAdornmentDistanceKey
            )
            notify()
        }
    }

    var sideDwellExpansionEnabled: Bool {
        get {
            guard defaults.object(forKey: sideDwellExpansionEnabledKey) != nil else {
                return true
            }
            return defaults.bool(forKey: sideDwellExpansionEnabledKey)
        }
        set {
            defaults.set(newValue, forKey: sideDwellExpansionEnabledKey)
            notify()
        }
    }

    var sideDwellDuration: Double {
        get {
            guard defaults.object(forKey: sideDwellDurationKey) != nil else {
                return Self.defaultSideDwellDuration
            }
            return Self.normalizedSideDwellDuration(
                defaults.double(forKey: sideDwellDurationKey)
            )
        }
        set {
            defaults.set(
                Self.normalizedSideDwellDuration(newValue),
                forKey: sideDwellDurationKey
            )
            notify()
        }
    }

    var enabledShortcuts: [ShortcutAction: ShortcutBinding] {
        var bindings = shortcuts
        if !shortcutAvailable(.toggleSplitLock) { bindings.removeValue(forKey: .toggleSplitLock) }
        return bindings
    }

    var shortcuts: [ShortcutAction: ShortcutBinding] {
        get {
            guard let data = defaults.data(forKey: shortcutsKey),
                  let decoded = try? JSONDecoder().decode([ShortcutAction: ShortcutBinding].self, from: data) else { return [:] }
            return decoded
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: shortcutsKey) }
            notify()
        }
    }


    var edgeThreshold: Double {
        get {
            guard defaults.object(forKey: edgeThresholdKey) != nil else {
                return Self.defaultEdgeThreshold
            }
            return Self.normalizedEdgeThreshold(
                defaults.double(forKey: edgeThresholdKey)
            )
        }
        set {
            defaults.set(
                Self.normalizedEdgeThreshold(newValue),
                forKey: edgeThresholdKey
            )
            notify()
        }
    }

    var cornerBand: Double {
        get {
            guard defaults.object(forKey: cornerBandKey) != nil else {
                return Self.defaultCornerBand
            }
            return Self.normalizedCornerBand(
                defaults.double(forKey: cornerBandKey)
            )
        }
        set {
            defaults.set(
                Self.normalizedCornerBand(newValue),
                forKey: cornerBandKey
            )
            notify()
        }
    }

    func resetDragDetectionSettings() {
        defaults.removeObject(forKey: edgeThresholdKey)
        defaults.removeObject(forKey: cornerBandKey)
        defaults.removeObject(forKey: sideDwellExpansionEnabledKey)
        defaults.removeObject(forKey: sideDwellDurationKey)
        notify()
    }

    var launchAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    func setLaunchAtLogin(_ enabled: Bool) throws {
        if let id = Bundle.main.bundleIdentifier, InstallationLifecycle.domains.contains(id) {
            try LoginOwnership.update(enabled, domain: id, service: SMAppService.mainApp)
        } else { try LoginItem.setEnabled(enabled) }
        notify()
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}
