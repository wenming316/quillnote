import Foundation
import CoreGraphics
import PencilKit

/// 套索工具：对 PKDrawing 的笔画做框选、移动、缩放、删除、剪切、复制、粘贴。
/// 纯逻辑，作用于一份 PKDrawing 快照，不涉及 SwiftUI 状态，便于稳定复用。
enum LassoService {

    /// 命中测试：返回路径（多边形，画布坐标）内笔画的索引。
    /// 判定规则：笔画任一控制点落在多边形内，或整条笔画的渲染边界完全被多边形包含。
    static func hitTest(_ drawing: PKDrawing, polygon: [CGPoint]) -> Set<Int> {
        guard polygon.count >= 3 else { return [] }
        let path = CGMutablePath()
        path.move(to: polygon[0])
        for p in polygon.dropFirst() { path.addLine(to: p) }
        path.closeSubpath()

        var result: Set<Int> = []
        for (i, stroke) in drawing.strokes.enumerated() {
            // 控制点（笔画局部坐标）经 transform 变换到画布坐标后判断。
            let inPath = stroke.path.contains { pt in
                path.contains(pt.location.applying(stroke.transform))
            }
            if inPath {
                result.insert(i)
                continue
            }
            // 短笔画可能只有少量控制点，用渲染边界中心兜底。
            let b = stroke.renderBounds
            if b.width > 0, b.height > 0,
               path.contains(CGPoint(x: b.midX, y: b.midY)) {
                result.insert(i)
            }
        }
        return result
    }

    /// 对指定索引的笔画施加仿射变换，返回新 drawing（其余笔画保持不变）。
    static func transform(_ drawing: PKDrawing, indices: Set<Int>,
                          by transform: CGAffineTransform) -> PKDrawing {
        var strokes = drawing.strokes
        for i in indices where i >= 0 && i < strokes.count {
            strokes[i].transform = strokes[i].transform.concatenating(transform)
        }
        return PKDrawing(strokes: strokes)
    }

    /// 删除指定索引的笔画。
    static func remove(_ drawing: PKDrawing, indices: Set<Int>) -> PKDrawing {
        let strokes = drawing.strokes.enumerated()
            .filter { !indices.contains($0.offset) }
            .map { $0.element }
        return PKDrawing(strokes: strokes)
    }

    /// 提取指定索引的笔画，组成一份独立 drawing（用于复制/剪切）。
    static func extract(_ drawing: PKDrawing, indices: Set<Int>) -> PKDrawing {
        let strokes = drawing.strokes.enumerated()
            .filter { indices.contains($0.offset) }
            .map { $0.element }
        return PKDrawing(strokes: strokes)
    }

    /// 把一份 drawing 的所有笔画追加到目标 drawing（用于粘贴 / 图案插入）。
    static func append(_ target: PKDrawing, _ source: PKDrawing) -> PKDrawing {
        var strokes = target.strokes
        strokes.append(contentsOf: source.strokes)
        return PKDrawing(strokes: strokes)
    }

    /// 选中笔画的包围盒（画布坐标）。
    static func bounds(_ drawing: PKDrawing, indices: Set<Int>) -> CGRect? {
        var box: CGRect?
        for (i, stroke) in drawing.strokes.enumerated() where indices.contains(i) {
            let b = stroke.renderBounds
            guard b.width > 0, b.height > 0 else { continue }
            box = box.map { $0.union(b) } ?? b
        }
        return box
    }

    /// 以某中心点缩放的变换（缩放 factor，支持 <1 缩小）。
    static func scaleTransform(factor: CGFloat, around center: CGPoint) -> CGAffineTransform {
        var t = CGAffineTransform(translationX: -center.x, y: -center.y)
        t = t.concatenating(CGAffineTransform(scaleX: factor, y: factor))
        t = t.concatenating(CGAffineTransform(translationX: center.x, y: center.y))
        return t
    }
}
