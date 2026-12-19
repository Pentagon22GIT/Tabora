import SwiftUI

struct SetupDemo: View {
    enum Scene { case assist, subdivide, comparison, menu }
    let scene: Scene
    var width: CGFloat = 224
    @Environment(\.accessibilityReduceMotion) var reduce
    let playback: DemoClock
    var body: some View {
        DemoTimeline(playback: playback, reduce: reduce) { elapsed in
            let duration: Double = 4.8
            let t =
                reduce ? 0.85 : elapsed.truncatingRemainder(dividingBy: duration) / duration
            return Canvas { context, size in
                context.scaleBy(x: size.width / 224, y: size.height / 140)
                let screen = PreviewWindow.screenSize
                switch scene {
                case .comparison:
                    let left = CGRect(x: 6, y: 6, width: 132, height: 128)
                    PreviewWindow.draw(context, left, tint: PreviewWindow.blue)
                    // Keep the same single adjustment, leaving more time to see the result.
                    let alignment = SwipeDiagram.position(t * 1.18)
                    let offset = alignment * 26
                    PreviewWindow.draw(
                        context, CGRect(x: 112 + offset, y: 6, width: 106 - offset, height: 128),
                        tint: PreviewWindow.teal)
                    if alignment < 1 {
                        context.fill(
                            Path(CGRect(x: 112 + offset, y: 6, width: 26 - offset, height: 128)),
                            with: .color(.red.opacity(0.24 * (1 - Double(alignment * alignment)))))
                    }
                case .menu, .assist:
                    let topic: GuideTopic = scene == .menu ? .menu : .edgePlacement
                    GuideDrawing.draw(topic, in: context, size: screen,
                                      phase: GuideDrawing.phase(elapsed, topic: topic, reduced: reduce))
                case .subdivide:
                    PlacementExample.draw(context, size: screen, scene: .subdivide, phase: t)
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
    let playback: DemoClock
    @Environment(\.accessibilityReduceMotion) var reduce
    var body: some View {
        DemoTimeline(playback: playback, reduce: reduce) { elapsed in
            let t = elapsed.truncatingRemainder(dividingBy: 2.5) / 2.5
            return SwipeDiagram(progress: reduce ? 0.7 : t, direction: .right)
        }
        .frame(width: 108)
    }
}
