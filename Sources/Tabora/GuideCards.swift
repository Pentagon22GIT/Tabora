import SwiftUI

/// Use a 1802 × 1088 point work area represented by the guide's 212 × 128 desktop.
struct GuideCards {
    let panel: CGRect
    let count: Int
    let layout: PickerCardLayout
    private let scale: CGFloat

    init(_ panel: CGRect, count: Int, scale: CGFloat = 8.5) {
        self.panel = panel
        self.scale = scale
        self.count = count
        layout = PickerCardLayout(viewportSize: CGSize(width: panel.width*scale, height: panel.height*scale), count: count)
    }

    // Start from one placed window, with no other groups or constraints.
    // A diagonally opposite quarter gets only the backdrop until it is connected.
    static func afterPlacement(in context: GraphicsContext, area: CGRect, zone: SnapZone, progress: CGFloat) {
        guard progress > 0, area.width > 0, zone != .maximize else { return }
        let layout = AssistLayoutPolicy.layoutZones(startingWith: zone, occupiedZones: [])
        for other in layout where other != zone {
            let connected = SplitLayoutGeometry.logicalSplitTopologyIsConnectedAndNonOverlapping(zones: [zone, other])
            let cards = GuideCards(other.previewFrame(in: area), count: connected ? 4 : 0, scale: 1802 / area.width)
            cards.reveal(in: context, progress: progress)
        }
    }

    func reveal(in context: GraphicsContext, progress: CGFloat) {
        guard progress > 0 else { return }
        if progress >= 1 { draw(in: context); return }
        // Fade the finished panel as a unit, including its background and thumbnails.
        var layer = context
        layer.opacity *= progress
        layer.drawLayer { draw(in: $0) }
    }

    var maxOffset: CGFloat { max(0, layout.size.height/scale - panel.height) }
    var rowStride: CGFloat { (layout.frame(at: layout.columns).minY - layout.frame(at: 0).minY)/scale }

    func rect(_ i: Int, offset: CGFloat = 0) -> CGRect {
        let r = layout.frame(at: i)
        return CGRect(x: panel.minX+r.minX/scale, y: panel.minY+r.minY/scale-min(maxOffset, max(0, offset)),
                      width: r.width/scale, height: r.height/scale)
    }

    func offsetForSelection(_ i: Int) -> CGFloat { max(0, rect(i).maxY - panel.maxY) }

    func tint(_ i: Int) -> Color {
        // Start with teal, next to the blue window that is already in place.
        let colors = PreviewWindow.colors
        return colors[(i + 1) % colors.count]
    }

    func draw(in context: GraphicsContext, selected: Int? = nil, pointer: CGPoint? = nil, offset: CGFloat = 0) {
        var ctx = context
        let mask = Path(roundedRect: panel.insetBy(dx: 0.65, dy: 0.65), cornerRadius: 4)
        ctx.clip(to: mask)
        ctx.fill(mask, with: .color(Color(nsColor: .windowBackgroundColor)))
        ctx.fill(mask, with: .color(Color(nsColor: InterfacePalette.pickerTint)))
        for i in 0..<count {
            let card = rect(i, offset: offset)
            guard panel.intersects(card) else { continue }
            let image = CGRect(x: card.minX, y: card.minY, width: card.width, height: card.height - 32/scale)
            let thumb = Path(roundedRect: image, cornerRadius: 2)
            ctx.fill(thumb, with: .color(Color(nsColor: InterfacePalette.thumbnailFill)))
            var preview = ctx
            preview.translateBy(x: image.minX+1, y: image.minY+1)
            preview.scaleBy(x: 0.44, y: 0.44)
            PreviewWindow.draw(preview, CGRect(x: 0, y: 0, width: (image.width-2)/0.44, height: (image.height-2)/0.44), tint: tint(i))
            let label = CGRect(x: card.minX+1, y: image.maxY+1.6, width: card.width * (i.isMultiple(of: 2) ? 0.65 : 0.45), height: 1.6)
            ctx.fill(Path(roundedRect: label, cornerRadius: 0.8), with: .color(.secondary))
            if selected == i {
                ctx.stroke(Path(roundedRect: card.insetBy(dx: 0.65, dy: 0.65), cornerRadius: 2),
                           with: .color(.accentColor), lineWidth: 1.5)
            } else if let pointer, card.contains(pointer) {
                ctx.stroke(thumb, with: .color(.accentColor), lineWidth: 1.3)
            }
        }
    }
}

extension GuideTopic {
    func slotSelection(after step: Int, upper: GuideCards, lower: GuideCards) -> PickerGrid.Position? {
        guard self == .tabSlots || self == .arrows else { return nil }
        let grids = [
            PickerGrid(zone: .topRight, count: upper.count),
            PickerGrid(zone: .bottomRight, count: lower.count)
        ]
        let actions: [PickerKey] = self == .tabSlots ? [.next, .previous] : [.next, .down, .up]
        var position: PickerGrid.Position?
        for press in presses.prefix(step) {
            // Both example panels contain the same windows in the same order.
            let selected = position?.index
            position = PickerGrid.move(actions[press.key], from: position, in: grids) { _ in selected }
        }
        return position
    }
}

extension GuideDrawing {
    func picker() {
        let groupClick: CGFloat = 0.38
        if topic != .group || t < groupClick { window(left, blue) }
        let cards = GuideCards(right, count: 10)
        switch topic {
        case .option, .tabSlots, .arrows:
            if topic == .option && step != 1 {
                GuideCards(right, count: 4).draw(in: ctx)
                return
            }
            let (top, bottom) = right.divided(atDistance: right.height/2, from: .minYEdge)
            let count = topic == .tabSlots ? 2 : 4
            let upper = GuideCards(top, count: count)
            let lower = GuideCards(bottom, count: count)
            let position = topic.slotSelection(after: step, upper: upper, lower: lower)
            upper.draw(in: ctx, selected: position?.region == 0 ? position?.index : nil)
            lower.draw(in: ctx, selected: position?.region == 1 ? position?.index : nil)
        case .keyboard:
            let grid = PickerGrid(zone: .rightHalf, count: cards.count)
            var position: PickerGrid.Position?
            for press in topic.presses.prefix(step) where press.key != 2 {
                position = PickerGrid.move(press.key == 0 ? .next : .previous, from: position, in: [grid])
            }
            if step == topic.presses.count, let position { window(right, cards.tint(position.index)) }
            else { cards.draw(in: ctx, selected: position?.index, offset: position.map { cards.offsetForSelection($0.index) } ?? 0) }
        case .cancel:
            if step == 0 { cards.draw(in: ctx) }
        case .group, .candidates:
            let scroll = topic == .candidates
            let index = scroll ? 4 : 0
            let destination = cards.rect(index, offset: scroll ? cards.rowStride : 0)
            let target = CGPoint(x: destination.midX, y: destination.midY)
            let pointer = move(CGPoint(x: 74, y: 62), target, from: 0.10)
            let click: CGFloat = scroll ? 0.66 : groupClick
            if t < click {
                cards.draw(in: ctx, pointer: pointer, offset: scroll ? cards.rowStride * ease(0.35, 0.53) : 0)
            } else if scroll {
                window(right, cards.tint(index))
            }
            if topic == .group && t >= click {
                let center = CGPoint(x: area.midX, y: area.midY)
                let p = move(target, center, from: 0.49)
                let x = center.x + 30*ease(0.69, 0.82)
                let (a,b) = area.divided(atDistance: x-area.minX, from: .minXEdge)
                window(a, blue)
                window(b, cards.tint(index))
                handle(CGPoint(x: x, y: center.y), active: p == center)
                cursor(CGPoint(x: p.x + (x-center.x), y: p.y), clicks: [click])
            } else { cursor(pointer, clicks: [click]) }
        default: break
        }
    }
}
