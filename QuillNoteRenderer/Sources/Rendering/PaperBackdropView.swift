import UIKit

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
        UIColor.white.setFill()
        ctx.fill(rect)

        guard style != .plain else { return }

        let lineColor = UIColor(red: 0.80, green: 0.85, blue: 0.92, alpha: 1.0)
        ctx.setStrokeColor(lineColor.cgColor)
        ctx.setLineWidth(1.0)

        let bounds = self.bounds
        switch style {
        case .plain:
            break
        case .ruled:
            let step: CGFloat = 44
            var y: CGFloat = 88
            while y < bounds.height {
                ctx.move(to: CGPoint(x: 0, y: y))
                ctx.addLine(to: CGPoint(x: bounds.width, y: y))
                y += step
            }
            ctx.strokePath()
        case .grid:
            let step: CGFloat = 48
            var x: CGFloat = step
            while x < bounds.width {
                ctx.move(to: CGPoint(x: x, y: 0))
                ctx.addLine(to: CGPoint(x: x, y: bounds.height))
                x += step
            }
            var y: CGFloat = step
            while y < bounds.height {
                ctx.move(to: CGPoint(x: 0, y: y))
                ctx.addLine(to: CGPoint(x: bounds.width, y: y))
                y += step
            }
            ctx.strokePath()
        }
    }
}
