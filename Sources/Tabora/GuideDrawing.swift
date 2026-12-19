import SwiftUI

extension GuideTopic {
    var keys: [String] {
        switch self {
        case .keyboard: return ["Tab", "⇧ Tab", "↩"]
        case .option: return ["⌥"]
        case .tabSlots: return ["Tab", "⇧ Tab"]
        case .arrows: return ["Tab", "↓", "↑"]
        case .cancel, .cancelResize: return ["esc"]
        default: return []
        }
    }

    // The key face and the change on screen read the same list of presses.
    var presses: [(time: CGFloat, key: Int)] {
        switch self {
        case .keyboard: return [(0.10, 0), (0.25, 0), (0.42, 1), (0.59, 1), (0.82, 2)]
        case .option: return [(0.23, 0), (0.69, 0)]
        case .tabSlots: return [(0.12, 0), (0.28, 0), (0.46, 0), (0.74, 1)]
        case .arrows: return [(0.12, 0), (0.28, 0), (0.46, 1), (0.74, 2)]
        case .cancel: return [(0.45, 0)]
        case .cancelResize: return [(0.66, 0)]
        default: return []
        }
    }
}

struct GuideKeycaps: View {
    let topic: GuideTopic
    let phase: CGFloat
    var body: some View {
        VStack(spacing: 9) {
            ForEach(Array(topic.keys.enumerated()), id: \.offset) { index, label in
                let down = topic.presses.contains { $0.key == index && (0..<0.075).contains(phase - $0.time) }
                Text(label).font(.system(size: 16, weight: .medium, design: .rounded))
                    .foregroundStyle(down ? Color.white : Color.primary)
                    .frame(width: 56, height: 34)
                    .background(RoundedRectangle(cornerRadius: 6).fill(down ? Color.accentColor : Color(nsColor: .controlBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.35)))
                    .shadow(color: .black.opacity(0.16), radius: 1, y: down ? 0 : 2)
                    .offset(y: down ? 2 : 0)
            }
        }.frame(width: 68, height: 140)
    }
}

/// A constant six-second loop, including a hold before the first action and after the result.
struct GuideDrawing {
    let ctx: GraphicsContext
    let topic: GuideTopic
    let t: CGFloat
    let area: CGRect
    let blue = PreviewWindow.blue
    let teal = PreviewWindow.teal
    var left: CGRect { area.divided(atDistance: area.width / 2, from: .minXEdge).slice }
    var right: CGRect { left.offsetBy(dx: left.width, dy: 0) }
    var floating: CGRect { PreviewWindow.floatingFrame(in: area) }
    var step: Int { topic.presses.prefix { $0.time <= t }.count }

    static func phase(_ elapsed: TimeInterval, topic: GuideTopic, reduced: Bool) -> CGFloat {
        if !reduced { return max(0, elapsed).truncatingRemainder(dividingBy: 6) / 6 }
        switch topic {
        case .menu, .undo, .menuPlacement: return 0.525
        case .release: return 0.69
        case .maximize: return 0.32
        case .edgePlacement, .corner, .detach: return 0.42
        case .keyboard: return 0.62
        case .cancelResize: return 0.69
        case .cancel: return 0.44
        case .option: return 0.29
        case .tabSlots, .arrows: return 0.5
        case .junction: return 0.4
        case .group: return 0.74
        case .mission: return 0.36
        default: return 0.60
        }
    }

    static func draw(_ topic: GuideTopic, in context: GraphicsContext, size: CGSize, phase: CGFloat) {
        var canvas = context
        let shape = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 6)
        canvas.clip(to: shape)
        canvas.fill(shape, with: .color(PreviewWindow.screenBackground))
        let scene = GuideDrawing(ctx: canvas, topic: topic, t: phase, area: PreviewWindow.workArea(in: size))
        switch topic {
        case .menu, .menuPlacement, .undo, .release: scene.menu()
        case .edgePlacement, .corner, .maximize, .detach: scene.drag()
        case .group, .candidates, .keyboard, .option, .tabSlots, .arrows, .cancel: scene.picker()
        case .junction, .cancelResize: scene.resize()
        case .mission: scene.mission()
        }
    }

    func ease(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
        let p = min(1, max(0, (t - start) / (end - start)))
        return p * p * (3 - 2 * p)
    }

    // Equal distances take equal time across scenes. Pause before clicking, never click in transit.
    func move(_ a: CGPoint, _ b: CGPoint, from start: CGFloat, speed: CGFloat = 98) -> CGPoint {
        let duration = max(0.045, hypot(b.x-a.x, b.y-a.y) / speed / 6)
        let p = ease(start, start+duration)
        return CGPoint(x: a.x+(b.x-a.x)*p, y: a.y+(b.y-a.y)*p)
    }

    func cursor(_ point: CGPoint, clicks: [CGFloat] = []) {
        for click in clicks where (0..<0.09).contains(t-click) {
            ResizeExample.click(ctx, at: point, progress: (t-click)/0.09)
        }
        ResizeExample.pointer(ctx, at: point)
    }

    func window(_ rect: CGRect, _ tint: Color) { PreviewWindow.draw(ctx, rect, tint: tint) }

    func drag() {
        let tab = topic == .detach
        let origin = tab ? CGPoint(x: 100, y: 37) : DragDetectionExample.titleBarGrip(in: floating)
        let size = PreviewWindow.screenSize
        let edge: CGPoint
        let zone: SnapZone
        switch topic {
        case .maximize: edge = CGPoint(x: 112, y: 2); zone = .maximize
        case .corner: edge = DragDetectionExample.contact(in: size, corner: true); zone = .topLeft
        default: edge = DragDetectionExample.contact(in: size, corner: false); zone = .leftHalf
        }
        let destination = zone.previewFrame(in: area)
        let approach = move(CGPoint(x: origin.x+18, y: origin.y+28), origin, from: 0.035)
        let pointer = move(origin, edge, from: 0.15)
        let arrival = 0.15 + hypot(edge.x-origin.x, edge.y-origin.y)/588
        let release = arrival + 0.17
        if tab {
            window(CGRect(x: 26, y: 29, width: 129, height: 89), blue)
            for i in 0..<(pointer.x > 96 ? 3 : 2) {
                ctx.fill(Path(roundedRect: CGRect(x: 29+i*29, y: 32, width: 26, height: 10), cornerRadius: 2),
                         with: .color(i == 2 ? DragDetectionExample.windowTint : blue.opacity(0.4)))
            }
        }
        if !tab || pointer.x <= 96 {
            let held = tab ? CGRect(x: pointer.x-20, y: pointer.y-6, width: 90, height: floating.height)
                : DragDetectionExample.heldFrame(at: pointer, size: floating.size)
            window(PreviewWindow.mix(held, destination, ease(release, release+0.045)), DragDetectionExample.windowTint)
        }
        if t >= arrival && t < release {
            DragDetectionExample.drawTarget(ctx, in: destination, opacity: ease(arrival, arrival+0.14/6))
        }
        GuideCards.afterPlacement(in: ctx, area: area, zone: zone, progress: ease(release+0.055, release+0.10))
        let rest = move(edge, CGPoint(x: destination.midX, y: destination.midY), from: release+0.10)
        cursor(t < 0.15 ? approach : t < release ? pointer : rest)
    }
}

extension GuideDrawing {
    func handle(_ point: CGPoint, active: Bool) {
        let style = AppSettings.defaultLinkedResizePresentationStyle
        if active && style.showsSharedBoundary { ResizeExample.drawBoundary(ctx, in: area, at: point.x) }
        if style.showsCenterControl { ResizeExample.drawHandle(ctx, at: point, active: active) }
    }

    func resize() {
        let cancel = topic == .cancelResize
        let center = CGPoint(x: area.midX, y: area.midY)
        let displacement = ease(0.29, 0.47)
        let x = center.x + 40*displacement
        let y = center.y + (cancel ? 0 : 26*displacement)
        let boundary = cancel && step > 0 ? center.x : x
        let (a,b) = area.divided(atDistance: boundary-area.minX, from: .minXEdge)
        window(a, blue)
        var p = move(CGPoint(x: 70, y: 46), center, from: 0.10)
        if t >= 0.29 { p = CGPoint(x: x, y: y) }
        if cancel {
            window(b, teal)
            handle(CGPoint(x: boundary, y: center.y), active: t >= 0.24 && step == 0)
        } else {
            let height = y - 31*ease(0.71, 0.84)
            let (top,bottom) = b.divided(atDistance: height-b.minY, from: .minYEdge)
            window(top, teal)
            window(bottom, PreviewWindow.orange)
            if t >= 0.24 && t < 0.53 {
                ResizeExample.drawBoundary(ctx, in: area, at: x)
            }
            if (0.24..<0.53).contains(t) || (0.67..<0.88).contains(t) {
                ResizeExample.drawBoundary(ctx, in: b, at: height, horizontal: true)
            }
            if t > 0.53 {
                p = move(CGPoint(x: x, y: y), CGPoint(x: b.midX, y: y), from: 0.55)
                p.y = height
            }
        }
        cursor(p)
    }

    func mission() {
        let pair = CGRect(x: 14, y: 44, width: 100, height: 62)
        let first = CGRect(x: 137, y: 13, width: 63, height: 50)
        let grip = CGPoint(x: pair.midX, y: pair.midY)
        let pointer = move(CGPoint(x: 168, y: 95), grip, from: 0.12)
        let zoom = ease(0.48, 0.68)
        if zoom < 1 {
            var background = ctx
            background.opacity = 1 - ease(0.48, 0.60)
            PreviewWindow.draw(background, first, tint: blue)
            PreviewWindow.draw(background, first.offsetBy(dx: 0, dy: 64), tint: teal)
        }
        let frame = PreviewWindow.mix(pair, area, zoom)
        PreviewWindow.drawGroup(ctx, area: frame, boundary: frame.midX)
        if pair.contains(pointer) && t < 0.48 {
            let radius = PreviewWindow.cornerRadius(for: CGRect(origin: .zero, size: CGSize(width: pair.width/2, height: pair.height)))
            ctx.stroke(Path(roundedRect: pair.insetBy(dx: -2, dy: -2), cornerRadius: radius+2),
                       with: .color(.accentColor), lineWidth: 2)
        }
        cursor(pointer, clicks: [0.48])
    }
}
