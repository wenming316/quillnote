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
    ///
    /// 关键稳定性修复：不直接改 `stroke.transform`。
    /// 对程序化构造的 stroke（图案/签名由 controlPoints 生成，transform 常为 .identity 且 path 为手工采样），
    /// 修改 transform 后再渲染/序列化会触发 PencilKit 内部崩溃（表现为点选插入图案即闪退），
    /// 且缩放常不生效。改为把变换「烘焙」进每个控制点坐标，用变换后的点重建 path，
    /// 新 stroke 的 transform 固定为 .identity —— 与原笔迹走同一条稳定渲染/序列化路径。
    /// - pointSizeScale：线宽同比缩放系数（v3.41）。坐标缩放 s 时线宽也 ×s，
    ///   保存方向必须传 1/s 严格互逆，保证「打开-保存」往返幂等、不衰减。
    ///   套索/图案等默认 1（线宽不变），不受影响。
    /// - minPointSize：缩放后再兜的最小线宽。只应在「设备显示方向」使用：
    ///   加载兜底 + 保存不兜底 ⇒ 逻辑线宽单调收敛到 max(原值, 下限/s)，有界不衰减；
    ///   若两方向都兜同一固定值会破坏互逆（v3.36 前的衰减根因之一）。
    static func transform(_ drawing: PKDrawing, indices: Set<Int>,
                          by transform: CGAffineTransform,
                          minPointSize: CGFloat = 0,
                          pointSizeScale: CGFloat = 1) -> PKDrawing {
        let strokes = drawing.strokes.enumerated().map { index, stroke -> PKStroke in
            guard indices.contains(index) else { return stroke }
            // 组合：先应用 stroke 自身 transform（点到画布），再应用本次变换。
            let combined = stroke.transform.concatenating(transform)
            // PKStrokePoint.location 只读：用初始化器重建点，保留其余笔触属性，仅替换坐标。
            // v3.41：线宽按 pointSizeScale 同比缩放（加载 ×s、保存 ×1/s，严格互逆），
            // 同一笔迹在任何设备上的「相对粗细」一致；v3.34/35 衰减的根因是只缩加载
            // 不缩保存，本版两方向对称后往返幂等。minPointSize 仅在显示方向兜底，
            // 收敛有界（见方法注释）。套索/图案传默认值，行为与 v3.36 完全一致。
            let bakedPoints: [PKStrokePoint] = stroke.path.map { point in
                var w = point.size.width * pointSizeScale
                var h = point.size.height * pointSizeScale
                if minPointSize > 0 {
                    w = max(w, minPointSize)
                    h = max(h, minPointSize)
                }
                let sized = CGSize(width: w, height: h)
                return PKStrokePoint(
                    location: point.location.applying(combined),
                    timeOffset: point.timeOffset,
                    size: sized,
                    opacity: point.opacity,
                    force: point.force,
                    azimuth: point.azimuth,
                    altitude: point.altitude
                )
            }
            guard !bakedPoints.isEmpty else { return stroke }
            let bakedPath = PKStrokePath(controlPoints: bakedPoints,
                                         creationDate: Date())
            return PKStroke(ink: stroke.ink, path: bakedPath,
                            transform: .identity, mask: stroke.mask)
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

    /// 以某中心点旋转的变换（弧度，正为顺时针）。
    static func rotationTransform(angle: CGFloat, around center: CGPoint) -> CGAffineTransform {
        var t = CGAffineTransform(translationX: -center.x, y: -center.y)
        t = t.concatenating(CGAffineTransform(rotationAngle: angle))
        t = t.concatenating(CGAffineTransform(translationX: center.x, y: center.y))
        return t
    }
}
