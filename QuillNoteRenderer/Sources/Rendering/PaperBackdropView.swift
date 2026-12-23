import UIKit

/// 纸张背景绘制（页面点坐标系）：供屏幕渲染、缩略图、PDF 导出共用同一套网格/横线逻辑。
enum PaperDraw {
    static func draw(in ctx: CGContext, rect: CGRect, style: PaperKind) {
        ctx.saveGState()
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fill(rect)
        guard style != .plain else {
            ctx.restoreGState()
            return
        }
        let lineColor = UIColor(red: 0.80, green: 0.85, blue: 0.92, alpha: 1.0)
        ctx.setStrokeColor(lineColor.cgColor)
        ctx.setLineWidth(1.0)
        switch style {
        case .plain:
            break
        case .ruled:
            let step: CGFloat = 44
            var y: CGFloat = 88
            while y < rect.height {
                ctx.move(to: CGPoint(x: rect.minX, y: rect.minY + y))
                ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + y))
                y += step
            }
            ctx.strokePath()
        case .grid:
            let step: CGFloat = 48
            var x: CGFloat = step
            while x < rect.width {
                ctx.move(to: CGPoint(x: rect.minX + x, y: rect.minY))
                ctx.addLine(to: CGPoint(x: rect.minX + x, y: rect.maxY))
                x += step
            }
            var y: CGFloat = step
            while y < rect.height {
                ctx.move(to: CGPoint(x: rect.minX, y: rect.minY + y))
                ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + y))
                y += step
            }
            ctx.strokePath()
        }
        ctx.restoreGState()
    }
}

/// 页面纸张背景（在页面点坐标系里绘制，随内容视图一起等比缩放）。
final class PaperBackdropView: UIView {
    var style: PaperKind = .ruled {
        didSet {
            if style != oldValue { setNeedsDisplay() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .white
        isOpaque = true
        contentMode = .redraw
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        PaperDraw.draw(in: ctx, rect: bounds, style: style)
    }
}
