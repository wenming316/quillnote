import UIKit

/// 页面背景视图（页面点坐标系，随 contentView 整体等比缩放）。
///
/// 用 Core Graphics `draw(_:)` 直接绘制，不依赖子视图布局时序与 CAShapeLayer 帧同步：
/// - 空白页：按正文纸型绘制（空白/横线/方格/点阵/五线谱/日程），几何与导出 PDF 完全一致；
/// - 文档/图片页：绘制 DocumentStore 渲染的底图（等比居中铺满）。
/// 纸型线宽按当前「页面点→屏幕点」缩放比例补偿，保证屏幕上始终约 1pt 可见
/// （不随整页缩小变成 0.3px 淡线，也不随放大变成粗线）。
final class PageBackgroundView: UIView {
    var template: String = "lined" {
        didSet { if template != oldValue { setNeedsDisplay() } }
    }
    var gridSpacing: CGFloat = 40 {
        didSet { if gridSpacing != oldValue { setNeedsDisplay() } }
    }
    var lineSpacing: CGFloat = 44 {
        didSet { if lineSpacing != oldValue { setNeedsDisplay() } }
    }
    var backgroundImage: UIImage? {
        didSet { setNeedsDisplay() }
    }
    /// 页面点 → 屏幕点 的当前缩放系数（由 PageViewportView 在视口变换时同步）。
    var renderScale: CGFloat = 1 {
        didSet {
            if abs(renderScale - oldValue) > 0.02 { setNeedsDisplay() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .white
        isOpaque = true
        contentMode = .redraw
        isUserInteractionEnabled = false
        clipsToBounds = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var lastDrawSize: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        // bounds 尺寸变化后必须重绘（draw 依赖 bounds 计算纸型/底图铺法）。
        if bounds.size != lastDrawSize {
            lastDrawSize = bounds.size
            setNeedsDisplay()
        }
    }

    /// 配置背景：只有参数真实变化才请求重绘。
    func configure(template: String, gridSpacing: CGFloat, lineSpacing: CGFloat, image: UIImage?) {
        var changed = false
        if self.template != template { self.template = template; changed = true }
        if self.gridSpacing != gridSpacing { self.gridSpacing = gridSpacing; changed = true }
        if self.lineSpacing != lineSpacing { self.lineSpacing = lineSpacing; changed = true }
        if self.backgroundImage !== image { self.backgroundImage = image; changed = true }
        if changed { setNeedsDisplay() }
    }

    override func draw(_ rect: CGRect) {
        guard let cg = UIGraphicsGetCurrentContext() else { return }
        UIColor.white.setFill()
        cg.fill(bounds)

        // 文档/图片页：只画底图，按「等比铺满（cover）」绘制。
        // 页面逻辑尺寸本身就取底图真实比例，正常情况即精确铺满；
        // 即便某处比例有细微出入，也保证整张纸面被底图完整覆盖，
        // 绝不出现「只画一条、其余空白」的错位。
        if let image = backgroundImage {
            let iw = image.size.width
            let ih = image.size.height
            guard iw > 0.5, ih > 0.5, bounds.width > 0.5, bounds.height > 0.5 else { return }
            let scale = max(bounds.width / iw, bounds.height / ih)
            let w = iw * scale
            let h = ih * scale
            let target = CGRect(x: (bounds.width - w) / 2,
                                y: (bounds.height - h) / 2,
                                width: w, height: h)
            cg.saveGState()
            cg.clip(to: bounds)
            image.draw(in: target)
            cg.restoreGState()
            return
        }

        // 屏幕视觉 1pt 对应的页面点数：纸型线宽按此放大，抵消整页缩放。
        let z = max(renderScale, 0.05)
        let unit = 1.0 / z
        let lw = max(1.0 * unit, 0.5)
        let lineColor = UIColor.blue.withAlphaComponent(0.22)
        let gridColor = UIColor.gray.withAlphaComponent(0.28)
        let marginColor = UIColor.red.withAlphaComponent(0.22)
        let w = bounds.width
        let h = bounds.height
        let grid = max(16, gridSpacing)
        let line = max(20, lineSpacing)

        cg.saveGState()
        cg.setLineCap(.butt)

        switch template {
        case "lined":
            cg.setStrokeColor(lineColor.cgColor)
            cg.setLineWidth(lw)
            var y: CGFloat = line
            while y < h {
                cg.move(to: CGPoint(x: 0, y: y)); cg.addLine(to: CGPoint(x: w, y: y))
                y += line
            }
            cg.strokePath()
            cg.setStrokeColor(marginColor.cgColor)
            cg.move(to: CGPoint(x: 48, y: 0)); cg.addLine(to: CGPoint(x: 48, y: h))
            cg.strokePath()

        case "grid":
            cg.setStrokeColor(gridColor.cgColor)
            cg.setLineWidth(max(0.8 * unit, 0.5))
            var x: CGFloat = 0
            while x <= w {
                cg.move(to: CGPoint(x: x, y: 0)); cg.addLine(to: CGPoint(x: x, y: h))
                x += grid
            }
            var y: CGFloat = 0
            while y <= h {
                cg.move(to: CGPoint(x: 0, y: y)); cg.addLine(to: CGPoint(x: w, y: y))
                y += grid
            }
            cg.strokePath()

        case "dots":
            cg.setFillColor(gridColor.cgColor)
            let r = max(1.0 * unit, 0.6)
            var y: CGFloat = grid * 0.2
            while y < h {
                var x: CGFloat = grid * 0.2
                while x < w {
                    cg.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
                    x += grid
                }
                y += grid
            }

        case "music":
            let gap = max(6, line / 4)
            cg.setStrokeColor(lineColor.cgColor)
            cg.setLineWidth(lw)
            var top: CGFloat = gap * 2
            while top + gap * 4 < h {
                for i in 0..<5 {
                    let y = top + gap * CGFloat(i)
                    cg.move(to: CGPoint(x: 0, y: y)); cg.addLine(to: CGPoint(x: w, y: y))
                }
                top += gap * 10
            }
            cg.strokePath()

        case "agenda":
            let row = max(36, lineSpacing)
            cg.setStrokeColor(lineColor.cgColor)
            cg.setLineWidth(lw)
            var y: CGFloat = row * 0.4
            while y < h {
                cg.move(to: CGPoint(x: 0, y: y)); cg.addLine(to: CGPoint(x: w, y: y))
                y += row
            }
            cg.strokePath()
            cg.setStrokeColor(marginColor.cgColor)
            cg.move(to: CGPoint(x: 72, y: 0)); cg.addLine(to: CGPoint(x: 72, y: h))
            cg.strokePath()

        default:
            break
        }
        cg.restoreGState()
    }
}
