import AppKit

/// The name, status and chevron share a single, keyboard-accessible hit target.
final class AppDisclosure: NSButton {
    private let nameField: NSTextField
    private let status = NSTextField(labelWithString: "")
    private let arrow = NSImageView()
    var changed: ((Bool) -> Void)?
    private(set) var expanded = false

    init(name: String, expanded: Bool) {
        nameField = .primaryLabel(name)
        super.init(frame: .zero)
        title = ""
        isBordered = false
        target = self
        action = #selector(toggle)
        toolTip = name
        setAccessibilityLabel(name)
        nameField.font = .systemFont(ofSize: 13, weight: .semibold)
        nameField.lineBreakMode = .byTruncatingTail
        nameField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        arrow.contentTintColor = .secondaryLabelColor
        for field in [arrow, nameField, status] as [NSView] {
            addSubview(field)
            field.translatesAutoresizingMaskIntoConstraints = false
            field.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 26),
            // Optical alignment within the margin, independent of the text and hit area.
            arrow.centerXAnchor.constraint(equalTo: leadingAnchor, constant: SettingsRow.textInset / 2 + 2),
            arrow.widthAnchor.constraint(equalToConstant: 14),
            nameField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: SettingsRow.textInset),
            nameField.trailingAnchor.constraint(lessThanOrEqualTo: status.leadingAnchor, constant: -8),
            status.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        setExpanded(expanded)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    func update(_ record: AppConstraintRecord) {
        let count = record.disabledInputs?.count ?? 0
        status.stringValue = record.snapExcluded == true ? L10n.text("apps.off")
            : count > 0 ? L10n.format("apps.disabledCount", count) : ""
        setAccessibilityHelp(status.stringValue)
    }

    private func setExpanded(_ value: Bool) {
        expanded = value
        arrow.image = NSImage(systemSymbolName: value ? "chevron.down" : "chevron.right", accessibilityDescription: nil)
        setAccessibilityExpanded(value)
    }

    @objc private func toggle() {
        setExpanded(!expanded)
        changed?(expanded)
    }
}
