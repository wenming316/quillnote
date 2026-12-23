import UIKit

/// 页面背景视图（页面点坐标系，随 contentView 等比缩放）：
/// - 空白页：按正文纸型绘制（空白/横线/方格/点阵/五线谱/日程），参数与导出 PDF 一致；
/// - 文档/图片页：显示 DocumentStore 渲染的底图（按缩放档位可提升分辨率）。
/// 纸型线条用 CAShapeLayer 矢量路径绘制，任意放大保持清晰。
final class PageBackgroundView: UIView {
    private let imageView = UIImageView()
    private let strokeLayer = CAShapeLayer()
    private let fillLayer = CAShapeLayer()
    private let marginLine = CAShapeLayer()

    var template: String = "lined"
    var gridSpacing: CGFloat = 40
    var lineSpacing: CGFloat = 44
    var backgroundImage: UIImage? {
        didSet {
            imageView.image = backgroundImage
            rebuild()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .white
        isOpaque = true
        imageView.contentMode = .scaleAspectFit
        imageView.backgroundColor = .clear
        addSubview(imageView)
        strokeLayer.fillColor = UIColor.clear.cgColor
        fillLayer.fillColor = UIColor.clear.cgColor
        marginLine.fillColor = UIColor.clear.cgColor
        layer.addSublayer(fillLayer)
        layer.addSublayer(strokeLayer)
        layer.addSublayer(marginLine)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds
        if strokeLayer.frame != bounds {
            rebuild()
        }
    }

    func configure(template: String, gridSpacing: CGFloat, lineSpacing: CGFloat, image: UIImage?) {
        let changed = self.template != template ||
                      self.gridSpacing != gridSpacing ||
                      self.lineSpacing != lineSpacing ||
                      self.backgroundImage !== image
        guard changed else { return }
        self.template = template
        self.gridSpacing = gridSpacing
        self.lineSpacing = lineSpacing
        self.backgroundImage = image
    }

    private func rebuild() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        strokeLayer.frame = bounds
        fillLayer.frame = bounds
        marginLine.frame = bounds
        guard bounds.width > 1, bounds.height > 1 else {
            strokeLayer.path = nil
            fillLayer.path = nil
            marginLine.path = nil
            return
        }
        // 文档/图片页：仅显示底图，不画纸型
        guard backgroundImage == nil else {
            strokeLayer.path = nil
            fillLayer.path = nil
            marginLine.path = nil
            return
        }

        let w = bounds.width
        let h = bounds.height
        let lineColor = UIColor.blue.withAlphaComponent(0.22)
        let gridColor = UIColor.gray.withAlphaComponent(0.28)
        let grid = max(16, gridSpacing)
        let line = max(20, lineSpacing)

        let stroke = UIBezierPath()
        let margin = UIBezierPath()
        var usesFill = false
        var strokeColor = gridColor
        var strokeWidth: CGFloat = 1

        switch template {
        case "lined":
            strokeColor = lineColor
            strokeWidth = 1
            var y: CGFloat = line
            while y < h {
                stroke.move(to: CGPoint(x: 0, y: y)); stroke.addLine(to: CGPoint(x: w, y: y)); y += line
            }
            margin.move(to: CGPoint(x: 48, y: 0)); margin.addLine(to: CGPoint(x: 48, y: h))
        case "grid":
            strokeColor = gridColor
            strokeWidth = 0.8
            var x: CGFloat = 0
            while x <= w { stroke.move(to: CGPoint(x: x, y: 0)); stroke.addLine(to: CGPoint(x: x, y: h)); x += grid }
            var y: CGFloat = 0
            while y <= h { stroke.move(to: CGPoint(x: 0, y: y)); stroke.addLine(to: CGPoint(x: w, y: y)); y += grid }
        case "dots":
            usesFill = true
            var y: CGFloat = grid * 0.2
            while y < h {
                var x: CGFloat = grid * 0.2
                while x < w {
                    stroke.append(UIBezierPath(ovalIn: CGRect(x: x, y: y, width: 2.4, height: 2.4)))
                    x += grid
                }
                y += grid
            }
        case "music":
            strokeColor = lineColor
            strokeWidth = 1
            let gap = max(6, line / 4)
            var top: CGFloat = gap * 2
            while top + gap * 4 < h {
                for i in 0..<5 {
                    let y = top + gap * CGFloat(i)
                    stroke.move(to: CGPoint(x: 0, y: y)); stroke.addLine(to: CGPoint(x: w, y: y))
                }
                top += gap * 10
            }
        case "agenda":
            strokeColor = lineColor
            strokeWidth = 1
            let row = max(36, lineSpacing)
            var y: CGFloat = row * 0.4
            while y < h {
                stroke.move(to: CGPoint(x: 0, y: y)); stroke.addLine(to: CGPoint(x: w, y: y)); y += row
            }
            margin.move(to: CGPoint(x: 72, y: 0)); margin.addLine(to: CGPoint(x: 72, y: h))
        default:
            break
        }

        if usesFill {
            fillLayer.path = stroke.cgPath
            fillLayer.fillColor = gridColor.cgColor
            strokeLayer.path = nil
        } else {
            strokeLayer.path = stroke.cgPath
            strokeLayer.strokeColor = strokeColor.cgColor
            strokeLayer.lineWidth = strokeWidth
            strokeLayer.fillColor = UIColor.clear.cgColor
            fillLayer.path = nil
        }

        marginLine.path = margin.isEmpty ? nil : margin.cgPath
        marginLine.strokeColor = UIColor.red.withAlphaComponent(0.25).cgColor
        marginLine.lineWidth = 1
    }
}
