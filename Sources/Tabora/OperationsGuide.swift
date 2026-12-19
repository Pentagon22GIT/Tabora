import AppKit

enum SettingsDestination: Equatable {
    case page(SettingsCategory), command(ShortcutAction), previews, edges, linked, assist, topic(GuideTopic)

    var category: SettingsCategory {
        switch self {
        case .page(let category): return category
        case .command: return .commands
        case .previews: return .general
        case .edges: return .detection
        case .linked: return .resize
        case .assist: return .movement
        case .topic: return .guide
        }
    }

    var label: String {
        switch self {
        case .topic(let topic): return topic.title
        case .command(let action): return category.title + " › " + action.title
        case .previews: return L10n.text("settings.general.show_window_previews")
        case .assist: return L10n.text("settings.general.assist.checkbox")
        default: return category.title
        }
    }
}

enum GuideSection: String, CaseIterable {
    case basics, choices, groups, recovery

    var title: String { L10n.text("operations.section." + rawValue) }
    var topics: [GuideTopic] {
        switch self {
        case .basics: return [.menu, .edgePlacement, .menuPlacement, .corner, .maximize, .detach]
        case .choices: return [.candidates, .keyboard, .tabSlots, .arrows, .option]
        case .groups: return [.group, .junction, .mission, .release]
        case .recovery: return [.cancel, .cancelResize, .undo]
        }
    }
}

enum GuideTopic: String, CaseIterable {
    case menu, edgePlacement, menuPlacement, corner, maximize, detach
    case candidates, keyboard, tabSlots, arrows, option
    case group, junction, mission, release
    case cancel, cancelResize, undo

    var title: String { L10n.text("operations." + rawValue) }
    var detailKey: String { "operations." + rawValue + ".detail" }
    var links: [SettingsDestination] {
        switch self {
        case .menu: return [.page(.commands), .page(.general)]
        case .edgePlacement, .corner: return [.edges, .page(.ratios)]
        case .maximize: return [.command(.maximize)]
        case .menuPlacement: return [.page(.commands), .page(.ratios)]
        case .candidates: return [.previews, .page(.tabRecords)]
        case .keyboard, .tabSlots, .arrows: return []
        case .option: return [.assist]
        case .detach: return [.edges]
        case .group, .junction, .release, .mission, .cancelResize: return [.linked]
        case .cancel: return [.topic(.candidates)]
        case .undo: return [.command(.restoreLast)]
        }
    }
}

final class GuideButton: NSButton {
    private let handler: () -> Void

    init(title: String, link: Bool = false, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        alignment = .left
        font = .systemFont(ofSize: link ? 12 : 13, weight: link ? .regular : .medium)
        contentTintColor = link ? .linkColor : InterfacePalette.primaryText
        target = self
        action = #selector(activate)
    }

    @objc private func activate() { handler() }
    required init?(coder: NSCoder) { fatalError() }
}

/// Clip the whole section once so internal rows share a straight divider.
final class GuideSectionStack: NSStackView {
    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 0
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }
}
