import SwiftUI

struct SetupDemo: View {
    enum Scene { case assist, subdivide, comparison, migration, menu }
    let scene: Scene
    var width: CGFloat = 224
    @Environment(\.accessibilityReduceMotion) var reduce
    @State private var start = Date()
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduce)) { clock in
            let duration: Double = scene == .menu ? 5.2 : 4.8
            let t =
                reduce ? 0.85 : clock.date.timeIntervalSince(start).truncatingRemainder(dividingBy: duration) / duration
            Canvas { context, size in
                context.scaleBy(x: size.width / 224, y: size.height / 140)
                let screen = PreviewWindow.screenSize
                let progress = SwipeDiagram.position(t)
                switch scene {
                case .comparison:
                    let left = CGRect(x: 6, y: 6, width: 132, height: 128)
                    PreviewWindow.draw(context, left, tint: Color(nsColor: InterfacePalette.previewBlue))
                    // Keep the same single adjustment, leaving more time to see the result.
                    let alignment = SwipeDiagram.position(t * 1.18)
                    let offset = alignment * 26
                    PreviewWindow.draw(
                        context, CGRect(x: 112 + offset, y: 6, width: 106 - offset, height: 128),
                        tint: Color(nsColor: InterfacePalette.previewTeal))
                    if alignment < 1 {
                        context.fill(
                            Path(CGRect(x: 112 + offset, y: 6, width: 26 - offset, height: 128)),
                            with: .color(.red.opacity(0.24 * (1 - Double(alignment * alignment)))))
                    }
                case .migration:
                    for x in [6.0, 118.0] {
                        context.fill(
                            Path(roundedRect: CGRect(x: x, y: 6, width: 100, height: 64), cornerRadius: 5),
                            with: .color(.secondary.opacity(0.14)))
                    }
                    let frame = CGRect(x: 12 + 112 * progress, y: 12 + sin(progress * .pi) * 50, width: 88, height: 52)
                    PreviewWindow.drawGroup(context, area: frame, boundary: frame.midX)
                    ResizeExample.pointer(context, at: CGPoint(x: frame.midX, y: frame.minY + 6))
                case .menu:
                    PreviewWindow.drawGroup(context, area: CGRect(x: 6, y: 27, width: 212, height: 107), boundary: 112)
                    let target = CGPoint(x: 171, y: 13)
                    context.draw(Image(systemName: "rectangle.split.2x1"), at: target)
                    let sinceClick = t * duration - 0.65
                    if sinceClick >= 0 {
                        let menu = CGRect(x: 108, y: 24, width: 105, height: 78)
                        context.fill(
                            Path(roundedRect: menu, cornerRadius: 6),
                            with: .color(Color(nsColor: InterfacePalette.settingsRow)))
                        context.stroke(
                            Path(roundedRect: menu, cornerRadius: 6), with: .color(.secondary.opacity(0.35)),
                            lineWidth: 0.8)
                        for i in 0..<5 {
                            context.fill(
                                Path(
                                    roundedRect: CGRect(x: 116, y: 34 + i * 14, width: i % 2 == 0 ? 56 : 76, height: 4),
                                    cornerRadius: 2), with: .color(.secondary.opacity(0.5)))
                        }
                    }
                    if (0..<1.28).contains(sinceClick) {
                        let phase = sinceClick / 1.28
                        let radius = 3 + 11 * (1 - pow(1 - phase, 2))
                        let trail = min(radius, 2 + 6 * (1 - phase))
                        let color = Color.accentColor.opacity(pow(1 - phase * phase, 2))
                        // A single moving edge with a continuous, inward-fading exposure trail.
                        let gradient = Gradient(stops: [
                            .init(color: color.opacity(0), location: 0),
                            .init(color: color.opacity(0.12), location: 0.38),
                            .init(color: color.opacity(0.48), location: 0.70),
                            .init(color: color.opacity(0.92), location: 0.86),
                            .init(color: color.opacity(0), location: 1),
                        ])
                        let ripple = Path(
                            ellipseIn: CGRect(
                                x: target.x - radius, y: target.y - radius,
                                width: radius * 2, height: radius * 2
                            ))
                        context.fill(
                            ripple,
                            with: .radialGradient(
                                gradient, center: target, startRadius: radius - trail, endRadius: radius
                            ))
                    }
                default:
                    PlacementExample.draw(
                        context, size: screen, scene: scene == .assist ? .assist : .subdivide, phase: t)
                }
            }
            .frame(width: width, height: width * 0.625)
            .background(PreviewWindow.screenBackground)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.secondary.opacity(0.18)))
        }
        .accessibilityHidden(true)
    }
}

struct SetupGestureDemo: View {
    @State private var start = Date()
    @Environment(\.accessibilityReduceMotion) var reduce
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduce)) { clock in
            let t = clock.date.timeIntervalSince(start).truncatingRemainder(dividingBy: 2.5) / 2.5
            SwipeDiagram(progress: reduce ? 0.7 : t, direction: .right)
        }
        .frame(width: 108)
    }
}
