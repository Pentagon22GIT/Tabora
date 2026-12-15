import AppKit

/// Passive, short-lived feedback for the Relative Gestures command.
final class SplitLockNotice: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private let label = NSTextField.primaryLabel("")
    private let symbol = NSImageView()
    private var dismissal: Timer?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isExcludedFromWindowsMenu = true
        level = .statusBar
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .labelColor
        symbol.symbolConfiguration = .init(pointSize: 16, weight: .medium)
        symbol.setAccessibilityElement(false)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(refreshMaterial),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    @objc private func refreshMaterial() {
        guard isVisible else { return }
        applyMaterial(size: frame.size, opaque: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
    }

    func applyMaterial(size: NSSize, opaque: Bool) {
        let bounds = NSRect(origin: .zero, size: size)
        let content = NSView(frame: bounds)
        content.autoresizingMask = [.width, .height]
        content.addSubview(symbol)
        content.addSubview(label)
        symbol.frame = NSRect(x: 14, y: floor((size.height - 20) / 2), width: 20, height: 20)
        label.frame = NSRect(x: 41, y: floor((size.height - label.intrinsicContentSize.height) / 2),
                             width: size.width - 56, height: ceil(label.intrinsicContentSize.height))
        let radius = size.height / 2
        if opaque {
            let solid = NoticeBackground(frame: bounds)
            solid.wantsLayer = true
            solid.layer?.cornerRadius = radius
            solid.layer?.masksToBounds = true
            solid.addSubview(content)
            contentView = solid
        } else if #available(macOS 26, *) {
            let glass = NSGlassEffectView(frame: bounds)
            glass.style = .regular
            glass.cornerRadius = radius
            glass.contentView = content
            contentView = glass
        } else {
            let effect = NSVisualEffectView(frame: bounds)
            effect.material = .popover
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = radius
            effect.layer?.masksToBounds = true
            effect.addSubview(content)
            contentView = effect
        }
        invalidateShadow()
    }

    func show(enabled: Bool, on screen: NSScreen?) {
        guard let bounds = (screen ?? NSScreen.main)?.visibleFrame else { return }
        dismissal?.invalidate()
        label.stringValue = L10n.text(enabled ? "notice.split_lock.on" : "notice.split_lock.off")
        symbol.image = NSImage(systemSymbolName: enabled ? "checkmark.circle.fill" : "minus.circle",
                               accessibilityDescription: nil)
        symbol.contentTintColor = enabled ? .controlAccentColor : .secondaryLabelColor
        let size = NSSize(width: ceil(label.intrinsicContentSize.width) + 56,
                          height: max(40, ceil(label.intrinsicContentSize.height) + 18))
        setFrame(NSRect(x: floor(bounds.midX - size.width / 2), y: bounds.maxY - size.height - 10,
                        width: size.width, height: size.height), display: false)
        applyMaterial(size: size, opaque: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
        orderFrontRegardless()
        let timer = Timer(timeInterval: 2, repeats: false) { [weak self] _ in
            self?.orderOut(nil)
        }
        dismissal = timer
        RunLoop.main.add(timer, forMode: .common)
    }
}

private final class NoticeBackground: NSView {
    override var wantsUpdateLayer: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateLayer() {
        layer?.backgroundColor = layerColor(InterfacePalette.settingsRow)
        layer?.borderWidth = 1
        layer?.borderColor = layerColor(.separatorColor)
    }
}
