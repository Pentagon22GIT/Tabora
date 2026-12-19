import SwiftUI

enum PlacementExample {
    static func draw(_ context: GraphicsContext, size: CGSize, scene: DemoScene, phase: CGFloat) {
        var ctx = context
        let screen = CGRect(origin: .zero, size: size)
        ctx.clip(to: Path(roundedRect: screen, cornerRadius: 6))
        let area = PreviewWindow.workArea(in: size)
        let (left, right) = area.divided(atDistance: area.width / 2, from: .minXEdge)
        let floating = PreviewWindow.floatingFrame(in: area)
        func ease(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
            let x = min(1, max(0, (phase-a)/(b-a)))
            return x*x*(3-2*x)
        }
        func between(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
            CGPoint(x:a.x+(b.x-a.x)*t, y:a.y+(b.y-a.y)*t)
        }
        // Keep the same point on the title bar under the pointer throughout the drag.
        func grip(_ r: CGRect) -> CGPoint { CGPoint(x:r.minX+0.42*r.width, y:r.minY+0.06*r.height) }
        func held(at p: CGPoint, size s: CGSize) -> CGRect {
            CGRect(x:p.x-0.42*s.width,y:p.y-0.06*s.height,width:s.width,height:s.height)
        }
        let pointer: CGPoint
        switch scene {
        case .restore:
            let previous = CGSize(width:137,height:75)
            let start = grip(area)
            pointer = between(start, CGPoint(x:start.x,y:start.y + area.height * 0.12), ease(0.12,0.41))
            let recovery = ease(0.12,0.32)
            let current = CGSize(width:area.width+(previous.width-area.width)*recovery,
                                 height:area.height+(previous.height-area.height)*recovery)
            PreviewWindow.draw(ctx,held(at:pointer,size:current),tint:.blue)
        case .replace, .subdivide:
            let subdivision: Bool = if case .subdivide = scene { true } else { false }
            let replacement = !subdivision
            let (upper, lower) = left.divided(atDistance:left.height/2,from:.minYEdge)
            let destination = subdivision ? upper : left
            let origin = subdivision ? left : floating
            let arrival: CGFloat = 0.43
            let release: CGFloat = 0.58
            let edge = DragDetectionExample.contact(in: size, corner: subdivision)
            pointer = between(DragDetectionExample.titleBarGrip(in: origin), edge, ease(0.12, arrival))
            let shrink = subdivision ? ease(0.21,0.35) : 1
            let dragSize = CGSize(width:origin.width+(floating.width-origin.width)*shrink,
                                  height:origin.height+(floating.height-origin.height)*shrink)
            let tint: Color = replacement ? .orange : .blue
            if replacement { PreviewWindow.draw(ctx,left,tint:.blue) }
            PreviewWindow.draw(ctx,right,tint:.teal)
            let heldWindow = DragDetectionExample.heldFrame(at: pointer, size: dragSize)
            let frame = PreviewWindow.mix(heldWindow, destination, ease(release, release + 0.05))
            PreviewWindow.draw(ctx, frame, tint: tint)
            if phase >= arrival && phase < release {
                DragDetectionExample.drawTarget(ctx, in: destination, opacity: ease(arrival, arrival + 0.14/4.8))
            }
            if subdivision && phase >= release + 0.06 {
                GuideCards(lower, count: 4).reveal(in: ctx, progress: ease(release + 0.06, release + 0.12))
            }
        default: return
        }
        ResizeExample.pointer(ctx,at:pointer)
    }
}
