import AppKit

final class SettingsSwitch: NSStackView {
    let control = NSSwitch()
    private let label: NSTextField
    var title: String { label.stringValue }
    var target: AnyObject? {
        get { control.target }
        set { control.target = newValue }
    }
    var action: Selector? {
        get { control.action }
        set { control.action = newValue }
    }
    var state: NSControl.StateValue {
        get { control.state }
        set { control.state = newValue }
    }
    var isEnabled: Bool {
        get { control.isEnabled }
        set { control.isEnabled = newValue; label.textColor = newValue ? InterfacePalette.primaryText : .disabledControlTextColor }
    }

    init(title: String, target: AnyObject?, action: Selector?) {
        label = NSTextField(wrappingLabelWithString: title)
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 12
        label.textColor = InterfacePalette.primaryText
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.controlSize = .small
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setAccessibilityLabel(title)
        addArrangedSubview(label)
        addView(control, in: .trailing)
        self.target = target
        self.action = action
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class SettingsRow: NSStackView {
    static let textInset: CGFloat = 28
    var onEnter: (() -> Void)? { didSet { updateTrackingAreas() } }
    private var hoverArea: NSTrackingArea?
    private var drawsDivider = false

    func configureEdges(first: Bool, last: Bool) {
        var corners: CACornerMask = []
        if first { corners.formUnion(isFlipped ? [.layerMinXMinYCorner, .layerMaxXMinYCorner] : [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
        if last { corners.formUnion(isFlipped ? [.layerMinXMaxYCorner, .layerMaxXMaxYCorner] : [.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        layer?.maskedCorners = corners
        layer?.masksToBounds = true
        drawsDivider = !last
        needsDisplay = true
    }

    var showsPreview = false { didSet { needsDisplay = true } }

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        wantsLayer = true
        spacing = 4
        edgeInsets = NSEdgeInsets(top: 8, left: Self.textInset, bottom: 8, right: Self.textInset)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        hoverArea = nil
        guard onEnter != nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }
    override func mouseEntered(with event: NSEvent) { onEnter?() }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // Repaint the whole invalidated surface when the active preview changes.
        (showsPreview ? InterfacePalette.selectedSettingsRow : InterfacePalette.settingsRow).setFill()
        bounds.fill()
        guard drawsDivider else { return }
        let thickness = 1 / (window?.backingScaleFactor ?? 1)
        let bottom = isFlipped ? bounds.maxY - thickness : bounds.minY
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.minX + Self.textInset, y: bottom, width: bounds.width - Self.textInset - edgeInsets.right, height: thickness).fill()
    }
}
