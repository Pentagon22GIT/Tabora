import SwiftUI

enum PreviewWindow {
    static let screenBackground = Color(nsColor: InterfacePalette.previewScreen)
    // The regular resize and exchange examples define the window colors for all demos.
    static let blue = Color.blue
    static let teal = Color.teal
    static let orange = Color.orange
    static let colors = [blue, teal, orange]

    static let lineThickness: CGFloat = 2.5
    static let linePitch: CGFloat = 6
    static let screenSize = CGSize(width: 224, height: 140)

    static func workArea(in size: CGSize) -> CGRect {
        CGRect(origin: .zero, size: size).insetBy(dx: 6, dy: 6)
    }

    static func floatingFrame(in area: CGRect) -> CGRect {
        CGRect(x: area.midX - 28, y: area.midY - 20, width: 86, height: 63)
    }

    static func drawGroup(_ ctx: GraphicsContext, area: CGRect, boundary: CGFloat, mode: String = "") {
        let left = CGRect(x: area.minX, y: area.minY, width: boundary - area.minX, height: area.height)
        let right = CGRect(x: boundary, y: area.minY, width: area.maxX - boundary, height: area.height)
        draw(ctx, left, tint: blue, proxy: mode == "lightweight", icon: "doc.text.fill")
        draw(ctx, right, tint: teal, proxy: ["lightweight","mainOnly"].contains(mode), icon: "photo.fill")
    }

    static func mix(_ a: CGRect, _ b: CGRect, _ p: CGFloat) -> CGRect {
        CGRect(x: a.minX + (b.minX-a.minX)*p, y: a.minY + (b.minY-a.minY)*p,
               width: a.width + (b.width-a.width)*p, height: a.height + (b.height-a.height)*p)
    }

    static func cornerRadius(for rect: CGRect) -> CGFloat {
        min(6, min(rect.width, rect.height) * 0.065)
    }

    static func draw(_ ctx: GraphicsContext, _ rect: CGRect, tint: Color, proxy: Bool = false, icon: String = "app.fill") {
        guard rect.width > 0, rect.height > 0 else { return }
        var ctx = ctx
        // A centered stroke straddles the edge and breaks up at 1x. Fill an
        // inside border instead, using the same outer arc as the background.
        let radius = cornerRadius(for: rect)
        let shape = Path(roundedRect: rect, cornerRadius: radius)
        ctx.fill(shape, with: .color(Color(nsColor: .windowBackgroundColor)))
        ctx.fill(shape, with: .color(tint.opacity(0.13)))
        if min(rect.width, rect.height) > 2 {
            var border = shape
            border.addRoundedRect(in: rect.insetBy(dx: 1, dy: 1),
                                  cornerSize: CGSize(width: max(0, radius-1), height: max(0, radius-1)))
            ctx.fill(border, with: .color(tint.opacity(0.65)), style: FillStyle(eoFill: true))
        }
        ctx.clip(to: shape)
        if proxy {
            ctx.draw(Image(systemName:icon),at:CGPoint(x:rect.midX,y:rect.midY))
            return
        }
        for i in 0..<3 {
            ctx.fill(Path(ellipseIn:CGRect(x:rect.minX+5+CGFloat(i)*4,y:rect.minY+5,width:2.6,height:2.6)),with:.color(tint.opacity(0.8)))
        }
        for (i, fraction) in [0.72,0.52,0.62].enumerated() {
            ctx.fill(Path(roundedRect:CGRect(x:rect.minX+7,y:rect.minY+18+CGFloat(i)*linePitch,width:max(0,rect.width-14)*fraction,height:lineThickness),cornerRadius:1),with:.color(tint.opacity(0.55)))
        }
    }
}

extension SnapZone {
    /// SnapZone uses a bottom-left origin. Guide canvases start at the top left.
    func previewFrame(in area: CGRect) -> CGRect {
        var rect = frame(in: area)
        rect.origin.y = area.minY + area.maxY - rect.maxY
        return rect
    }
}
