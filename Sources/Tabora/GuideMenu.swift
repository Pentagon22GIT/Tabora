import SwiftUI

/// The menu bar and popover are drawn in the same 224 × 140 space as the windows.
/// No strings, screenshots or live menu items are needed in either guide.
extension GuideDrawing {
    // Keep the guide compact, with the demonstrated actions in menu order.
    private enum MenuRow: Int, CaseIterable {
        case pause, left, right, top, bottom, maximize, undo, group, settings, quit

        static let height = PreviewWindow.linePitch
        static let icon = CGPoint(x: 163, y: 9)
        static let width: CGFloat = 84
        static let panel = CGRect(x: icon.x - width/2, y: 20, width: width,
                                  height: 12 + CGFloat(allCases.count) * height)

        var frame: CGRect {
            CGRect(x: Self.panel.minX + 4, y: Self.panel.minY + 6 + CGFloat(rawValue) * Self.height,
                   width: Self.panel.width - 8, height: Self.height)
        }

        var lineWidth: CGFloat {
            switch self {
            case .pause: return 40
            case .left, .top: return 50
            case .right, .bottom: return 46
            case .maximize: return 42
            case .undo: return 56
            case .group: return 52
            case .settings: return 29
            case .quit: return 43
            }
        }

        var target: CGPoint { CGPoint(x: frame.minX + 7 + lineWidth/2, y: frame.midY) }
    }

    func menu() {
        let icon = MenuRow.icon
        let start = CGPoint(x: 109, y: 60)
        let hit = CGPoint(x: icon.x + 5, y: icon.y + 3)
        let chosen: MenuRow?
        switch topic {
        case .menuPlacement: chosen = .top
        case .undo: chosen = .undo
        case .release: chosen = .group
        default: chosen = nil
        }
        menuBackground()

        let close: CGFloat = chosen == nil ? 0.81 : chosen == .group ? 0.76 : 0.58
        let reveal = ease(0.24, 0.28) * (1 - ease(close, close + 0.03))
        let pressed = (0.21..<0.24).contains(t) || (chosen == nil && (0.78..<close).contains(t))
        drawMenuBar(icon, open: reveal > 0, pressed: pressed)
        var pointer = move(start, hit, from: 0.07)
        if let chosen, t >= 0.31 {
            pointer = move(hit, chosen.target, from: 0.31)
        }
        let submenuWidth: CGFloat = 66
        let submenu = CGRect(x: MenuRow.panel.minX - submenuWidth - 1, y: MenuRow.group.frame.minY - 4,
                             width: submenuWidth, height: 8 + 2 * MenuRow.height)
        if chosen == .group, t >= 0.54 {
            pointer = move(MenuRow.group.target, CGPoint(x: submenu.midX, y: MenuRow.group.frame.midY), from: 0.54)
        }
        if reveal > 0 {
            var panel = ctx
            panel.opacity = reveal
            panel.translateBy(x: 0, y: -3 * (1 - reveal))
            panel.drawLayer { layer in
                glass(layer, MenuRow.panel)
                for row in MenuRow.allCases {
                    let selected = chosen == row && (row.frame.contains(pointer) || (row == .group && t >= 0.50))
                    menuLine(layer, row.frame, length: row.lineWidth,
                             selected: selected, pressed: row != .group && t >= 0.55)
                }
                if chosen == .group && t >= 0.50 {
                    glass(layer, submenu)
                    for index in 0..<2 {
                        let frame = CGRect(x: submenu.minX + 4, y: submenu.minY + 4 + CGFloat(index) * MenuRow.height,
                                           width: submenu.width - 8, height: MenuRow.height)
                        let selected = frame.contains(pointer)
                        menuLine(layer, frame, length: index == 0 ? 41 : 32,
                                 selected: selected, pressed: t >= 0.73)
                    }
                }
            }
        }
        if chosen == nil && t >= 0.84 { pointer = move(hit, start, from: 0.84) }
        cursor(pointer)
    }

    private func menuBackground() {
        let desktop = CGRect(x: 6, y: 23, width: 212, height: 111)
        switch topic {
        case .menuPlacement:
            let top = SnapZone.topHalf.previewFrame(in: desktop)
            window(PreviewWindow.mix(floating, top, ease(0.61, 0.70)), blue)
            GuideCards.afterPlacement(in: ctx, area: desktop, zone: .topHalf, progress: ease(0.71, 0.755))
        case .undo:
            window(PreviewWindow.mix(desktop, floating, ease(0.61, 0.70)), blue)
        case .release:
            PreviewWindow.drawGroup(ctx, area: desktop, boundary: desktop.midX)
            if t < 0.79 { handle(CGPoint(x: desktop.midX, y: desktop.midY), active: false) }
        default:
            window(CGRect(x: 37, y: 41, width: 112, height: 75), blue)
        }
    }

    private func drawMenuBar(_ icon: CGPoint, open: Bool, pressed: Bool) {
        ctx.fill(Path(CGRect(x: 0, y: 0, width: 224, height: 18)), with: .color(Color(nsColor: .windowBackgroundColor)))
        ctx.fill(Path(CGRect(x: 0, y: 17.5, width: 224, height: 0.5)), with: .color(.primary.opacity(0.15)))
        for (x, width) in [(10, 19), (36, 13), (56, 15), (181, 11), (199, 15)] {
            ctx.fill(Path(roundedRect: CGRect(x: x, y: 7, width: width, height: 4), cornerRadius: 2),
                     with: .color(.primary.opacity(0.23)))
        }
        if open || pressed {
            ctx.fill(Path(roundedRect: CGRect(x: icon.x-12, y: 1, width: 24, height: 16), cornerRadius: 4),
                     with: .color(pressed ? .accentColor : .primary.opacity(0.14)))
        }
        var glyph = ctx.resolve(Image(systemName: TaboraApp.statusSymbol))
        glyph.shading = .color(pressed ? .white : .primary)
        ctx.draw(glyph, in: CGRect(x: icon.x-7, y: icon.y-5, width: 14, height: 10))
    }

    private func glass(_ layer: GraphicsContext, _ frame: CGRect) {
        let shape = Path(roundedRect: frame, cornerRadius: 9)
        let base = Color(nsColor: .windowBackgroundColor)
        let solid = layer.environment.accessibilityReduceTransparency
        let colors = [base.opacity(0.87), base.opacity(0.56), base.opacity(0.79)]
        let top = CGPoint(x: frame.midX, y: frame.minY)
        let bottom = CGPoint(x: frame.midX, y: frame.maxY)
        var shadow = layer
        shadow.addFilter(.shadow(color: .black.opacity(0.25), radius: 4, y: 2))
        shadow.fill(shape, with: .color(base))
        if !solid {
            // Diffuse only the simulated desktop under the popover.
            var backdrop = layer
            backdrop.clip(to: shape)
            backdrop.addFilter(.blur(radius: 3))
            backdrop.drawLayer { context in
                context.fill(Path(CGRect(origin: .zero, size: PreviewWindow.screenSize)),
                             with: .color(PreviewWindow.screenBackground))
                GuideDrawing(ctx: context, topic: topic, t: t, area: area).menuBackground()
            }
            layer.fill(shape, with: .linearGradient(Gradient(colors: colors), startPoint: top, endPoint: bottom))
        }
        layer.stroke(shape, with: .color(.black.opacity(0.16)), lineWidth: 0.6)
        layer.stroke(Path(roundedRect: frame.insetBy(dx: 0.6, dy: 0.6), cornerRadius: 8.4),
                     with: .linearGradient(Gradient(colors: [.white.opacity(0.46), .white.opacity(0.10)]),
                                           startPoint: top, endPoint: bottom), lineWidth: 0.75)
    }

    private func menuLine(_ layer: GraphicsContext, _ frame: CGRect, length: CGFloat,
                          selected: Bool, pressed: Bool) {
        if selected {
            layer.fill(Path(roundedRect: frame, cornerRadius: 4), with: .color(.accentColor))
            if pressed { layer.fill(Path(roundedRect: frame, cornerRadius: 4), with: .color(.black.opacity(0.24))) }
        }
        let thickness = PreviewWindow.lineThickness
        let scale = layer.environment.displayScale
        let top = ((frame.midY - thickness / 2) * scale).rounded() / scale
        let line = CGRect(x: frame.minX + 7, y: top, width: length, height: thickness)
        layer.fill(Path(roundedRect: line, cornerRadius: thickness / 2),
                   with: .color(selected ? .white : .primary.opacity(0.36)))
    }
}
