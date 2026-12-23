import UIKit
import PencilKit

/// 内置示例笔迹：完全在「页面点坐标系」里程序化生成，跨设备是同一份数据。
/// iPad / iPhone 打开示例页即可直接比较：同一笔画相对粗细应完全一致。
enum DemoInk {
    static func drawing(logicalSize: CGSize) -> PKDrawing {
        let w = logicalSize.width
        let h = logicalSize.height
        var strokes: [PKStroke] = []

        // 1) 五条长度相同、粗细递增的水平线：从细笔到粗笔
        let widths: [CGFloat] = [2, 4, 8, 16, 32]
        for (i, lineWidth) in widths.enumerated() {
            let y = h * (0.14 + CGFloat(i) * 0.085)
            var pts: [CGPoint] = []
            for k in 0...40 {
                let x = w * 0.12 + w * 0.76 * CGFloat(k) / 40.0
                pts.append(CGPoint(x: x, y: y))
            }
            strokes.append(stroke(points: pts, width: lineWidth))
        }

        // 2) 手写感波浪线（中等线宽）
        var wave: [CGPoint] = []
        for k in 0...80 {
            let t = Double(k) / 80.0
            let x = w * 0.12 + w * 0.76 * CGFloat(t)
            let y = h * 0.60 + CGFloat(sin(t * Double.pi * 4)) * h * 0.045
            wave.append(CGPoint(x: x, y: y))
        }
        strokes.append(stroke(points: wave, width: 5))

        // 3) 椭圆闭环（验证曲线场景下相对粗细）
        var loop: [CGPoint] = []
        for k in 0...72 {
            let a = Double(k) / 72.0 * 2.0 * Double.pi
            let x = w * 0.5 + CGFloat(cos(a)) * w * 0.18
            let y = h * 0.78 + CGFloat(sin(a)) * w * 0.10
            loop.append(CGPoint(x: x, y: y))
        }
        strokes.append(stroke(points: loop, width: 8))

        return PKDrawing(strokes: strokes)
    }

    private static func stroke(points: [CGPoint], width: CGFloat) -> PKStroke {
        let pts = points.enumerated().map { index, p -> PKStrokePoint in
            PKStrokePoint(
                location: p,
                timeOffset: TimeInterval(index) * 0.01,
                size: CGSize(width: width, height: width),
                opacity: 1,
                force: 1,
                azimuth: 0,
                altitude: .pi / 2
            )
        }
        let path = PKStrokePath(controlPoints: pts, creationDate: Date())
        return PKStroke(ink: PKInk(.pen, color: .black), path: path, transform: .identity, mask: nil)
    }
}
