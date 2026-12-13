import AppKit
import ApplicationServices

enum SetupPanel {
    case control, desktop, recording

    var stage: SetupStage {
        switch self {
        case .control: return .control
        case .desktop: return .desktop
        case .recording: return .recording
        }
    }

    var url: URL {
        switch self {
        case .control: return WindowControlPermissionText.settingsURL
        case .desktop:
            let anchor = ProcessInfo.processInfo.operatingSystemVersion.majorVersion <= 26 ? "" : "?windowTiling"
            return URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension" + anchor)!
        case .recording:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
        }
    }
}

final class SetupSystemPanel {
    static let labels = ["guide.edge", "guide.top", "guide.option", "guide.mission"]
    private lazy var fallbackLabels: [String: Int] = {
        var labels: [String: Int] = [:]
        for (index, key) in Self.labels.enumerated() {
            for language in AppLanguage.allCases {
                labels[L10n.text(key, language: language)] = index
            }
        }
        return labels
    }()
    private let identifiers = [
        "tile-on-edge-drag", "tile-on-top-edge-drag",
        "tile-option-accelerator", "enter-mission-control-by-top-window-drag",
    ]
    private var controls = [String: AXUIElement]()
    private var moved: (window: AXUIElement, original: CGPoint, target: CGPoint)?
    private var app: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first
    }

    func open(_ panel: SetupPanel) -> Bool {
        controls.removeAll()
        return NSWorkspace.shared.open(panel.url)
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    private var mainWindow: AXUIElement? {
        guard AXIsProcessTrusted(), let app else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.2)
        guard let item = attribute(root, kAXMainWindowAttribute),
            CFGetTypeID(item) == AXUIElementGetTypeID()
        else { return nil }
        return (item as! AXUIElement)
    }

    private func position(_ window: AXUIElement) -> CGPoint? {
        guard let raw = attribute(window, kAXPositionAttribute), CFGetTypeID(raw) == AXValueGetTypeID() else {
            return nil
        }
        var point = CGPoint.zero
        return AXValueGetValue(raw as! AXValue, .cgPoint, &point) ? point : nil
    }

    private func place(_ window: AXUIElement, at point: CGPoint) -> Bool {
        var origin = point
        guard let value = AXValueCreate(.cgPoint, &origin) else { return false }
        return AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value) == .success
    }

    // WindowServer reports global points from the top-left of the primary display.
    // Bounds are available before control permission; no screen image is requested.
    func visibleFrame() -> CGRect? {
        guard let pid = app?.processIdentifier, let top = NSScreen.screens.first?.frame.maxY,
            let windows = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements],
                kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        for item in windows {
            guard (item[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                item[kCGWindowLayer as String] as? Int == 0,
                let bounds = item[kCGWindowBounds as String] as? [String: Any],
                let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                rect.width >= 540, rect.height >= 350
            else { continue }
            return CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
        }
        return nil
    }

    static let gap: CGFloat = 8

    static func guideFrame(beside settings: CGRect, area: CGRect, width: CGFloat) -> CGRect {
        let height = min(area.height, max(540, settings.height))
        var x = settings.maxX + gap
        if x + width > area.maxX && settings.minX - gap - width >= area.minX {
            x = settings.minX - gap - width
        }
        return CGRect(
            x: max(area.minX, min(x, area.maxX - width)),
            y: max(area.minY, min(settings.maxY - height, area.maxY - height)),
            width: width, height: height)
    }

    func adjacentGuide(for frame: CGRect, allowMove: Bool) -> CGRect? {
        guard
            let screen = NSScreen.screens.max(by: {
                $0.frame.intersection(frame).area < $1.frame.intersection(frame).area
            }), screen.frame.intersects(frame)
        else { return nil }
        let area = screen.visibleFrame.insetBy(dx: 10, dy: 10)
        let width = min(344, max(290, area.width * 0.29))
        let available = area.width - frame.width - Self.gap
        if allowMove, frame.maxX + Self.gap + width > area.maxX, available >= width,
            let window = mainWindow, let old = position(window),
            abs(old.x - frame.minX) < 3,
            let top = NSScreen.screens.first?.frame.maxY, abs(old.y - (top - frame.maxY)) < 3
        {
            let origin = CGPoint(x: area.maxX - width - Self.gap - frame.width, y: old.y)
            if place(window, at: origin) {
                let original = moved.flatMap { CFEqual($0.window, window) ? $0.original : nil } ?? old
                moved = (window, original, origin)
                if let actual = position(window) {
                    let updated = CGRect(
                        x: actual.x, y: top - actual.y - frame.height,
                        width: frame.width, height: frame.height)
                    return Self.guideFrame(beside: updated, area: area, width: width)
                }
            }
        }
        return Self.guideFrame(beside: frame, area: area, width: width)
    }

    func restorePosition() {
        if let moved, let now = position(moved.window),
            hypot(now.x - moved.target.x, now.y - moved.target.y) < 3
        {
            _ = place(moved.window, at: moved.original)
        }
        moved = nil
        controls.removeAll()
    }

    func discover() {
        guard let window = mainWindow else { return }
        controls.removeAll()
        func visit(_ element: AXUIElement, depth: Int) {
            guard depth < 12, controls.count < identifiers.count else { return }
            let role = attribute(element, kAXRoleAttribute) as? String
            if role == "AXList" || role == "AXOutline" || role == "AXToolbar" { return }
            if let id = attribute(element, kAXIdentifierAttribute) as? String, identifiers.contains(id) {
                controls[id] = element
                return
            }
            if ProcessInfo.processInfo.operatingSystemVersion.majorVersion <= 26,
                role == "AXCheckBox" || role == "AXSwitch"
            {
                let label =
                    attribute(element, kAXDescriptionAttribute) as? String
                    ?? attribute(element, kAXTitleAttribute) as? String
                if let label, let index = fallbackLabels[label]
                {
                    controls[identifiers[index]] = element
                    return
                }
            }
            let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
            for child in children { visit(child, depth: depth + 1) }
        }
        visit(window, depth: 0)
        if let first = controls[identifiers[0]] {
            AXUIElementPerformAction(first, "AXScrollToVisible" as CFString)
        }
    }

    private func value(_ item: AXUIElement) -> Bool? {
        (attribute(item, kAXValueAttribute) as? NSNumber)?.boolValue
    }

    func states() -> [Bool?] {
        identifiers.map { id in controls[id].flatMap(value) }
    }
}

extension CGRect {
    fileprivate var area: CGFloat { isNull ? 0 : width * height }
}
