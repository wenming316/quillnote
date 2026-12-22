import SwiftUI
import PencilKit
import UIKit
import Foundation

/// ============================================================================
/// P1 PoC —— 画布坐标架构迁移可行性验证（独立工作树 p1-zoom-poc，不发版）
/// ============================================================================
///
/// 验证目标（对应迁移方案 P1 / 最大风险点）：
///   1) drawing 恒持「页面点坐标」：逻辑画布长边 1400，device 适配不碰任何 PKStrokePoint；
///   2) base × user 两级 zoomScale 能否稳定落在 PencilKit 的 zoomScale 上；
///   3) 背景层按「总缩放 + 总偏移」变换后，能否与笔迹在任意缩放/旋转级别精确对齐。
///
/// 三条不变量（POC 遵守）：
///   - 磁盘/内存中的 drawing 永远是页面点坐标，尺寸变化不改写笔迹、不触发 save；
///   - 设备适配 = 设 canvas.contentSize / zoomScale / contentOffset，不改 drawing；
///   - 尺寸变化只重排 viewport（重算 base），不重建 drawing、不动撤销栈。
///
/// 操作方式（真机/模拟器验证）：
///   在 LibraryView 任意处无需操作——本 PoC 由 App 入口环境变量 ZOOM_POC=1 切换。
///   进入后：写一笔 → 旋转设备 → 双指捏合 → 观察「红色背景十字/网格」与笔迹是否始终贴合。
///   屏幕顶部实时显示 base / user / total / drawing 控制点数，便于抓数取证。
///
/// 注意：本文件只用于可行性取证，不接入生产保存路径，不改变 InkStore / InkCanvasView / EditorView。
/// ============================================================================

// MARK: - PoC 几何（与 InkStore 逻辑坐标同规则）

private enum PoCGeometry {
    /// 逻辑画布长边（point），与 InkStore.logicalLongSide 一致。
    static let logicalLongSide: CGFloat = 1400
    /// A4 比例（w/h），PoC 固定用 A4 纸型验证。
    static let aspect: CGFloat = 595.0 / 842.0

    /// 逻辑画布尺寸（页面点）：长边锁 1400，比例取 A4。
    static var logicalCanvas: CGSize {
        let a = aspect
        if a >= 1 { return CGSize(width: logicalLongSide, height: logicalLongSide / a) }
        return CGSize(width: logicalLongSide * a, height: logicalLongSide)
    }

    /// base = fit宽 / 逻辑画布宽：把逻辑页面点铺到设备可视宽度。
    static func baseZoom(viewSize: CGSize) -> CGFloat {
        guard viewSize.width > 4, viewSize.height > 4 else { return 1 }
        let logical = logicalCanvas
        // 等比适应：取宽、高中较小的缩放，保证整页可见（与 aspectFit 同规则）。
        return min(viewSize.width / logical.width, viewSize.height / logical.height)
    }
}

// MARK: - PoC 画布（UIViewRepresentable）

/// 承载「页面点坐标」drawing 的 PencilKit 画布。
/// 关键：updateUIView 在尺寸变化时**只重排 viewport**（base 变化 → zoomScale 变化），
///       绝不重新设置 canvas.drawing（避免烘焙/污染页面点坐标）。
private struct PoCCanvas: UIViewRepresentable {
    /// 每页 drawing：页面点坐标，外部持有（PoC 用 State，不落盘）。
    @Binding var drawing: PKDrawing
    /// 当前可视尺寸（GeometryReader 提供）。
    let viewSize: CGSize
    /// base × user 合成后的总缩放，回传给 SwiftUI 供背景层套用。
    @Binding var totalZoom: CGFloat
    /// 内容原点（contentOffset），回传给背景层做平移对齐。
    @Binding var contentOffset: CGPoint
    /// 当前控制点数，回传供屏幕抓数。
    @Binding var pointCount: Int

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.clipsToBounds = true
        // ① drawing 直接是页面点坐标，绝不 toDevice 烘焙。
        canvas.drawing = self.drawing
        // ② 内容尺寸 = 逻辑画布（页面点）。
        canvas.contentSize = PoCGeometry.logicalCanvas
        // ③ 设备适配：zoomScale = base（user 初始 1）。
        let base = PoCGeometry.baseZoom(viewSize: self.viewSize)
        canvas.minimumZoomScale = base
        canvas.maximumZoomScale = base * 20
        canvas.zoomScale = base
        canvas.bouncesZoom = false
        canvas.alwaysBounceVertical = false
        canvas.drawingPolicy = .anyInput
        canvas.delegate = context.coordinator
        // 恢复原生捏合缩放（替换 delegate 后需显式提供 viewForZooming）。
        context.coordinator.totalZoom = self.$totalZoom
        context.coordinator.contentOffset = self.$contentOffset
        context.coordinator.pointCount = self.$pointCount
        context.coordinator.base = base
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        let base = PoCGeometry.baseZoom(viewSize: self.viewSize)
        context.coordinator.base = base
        // 尺寸变化（旋转/分屏）：只更新 zoom 上下界与 base，不碰 drawing。
        if abs(canvas.minimumZoomScale - base) > 0.0001 {
            canvas.minimumZoomScale = base
            canvas.maximumZoomScale = base * 20
        }
        // user 缩放（捏合）由 PencilKit 原生维护 zoomScale；这里不主动写回，
        // 只在 base 变化导致总缩放越界时收敛到合法区间。
        let lo = base, hi = base * 20
        if canvas.zoomScale < lo { canvas.zoomScale = lo }
        if canvas.zoomScale > hi { canvas.zoomScale = hi }
        // 同步回传背景层所需的总缩放与偏移（幂等，编辑期主线程）。
        context.coordinator.report(canvas)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var totalZoom: Binding<CGFloat> = .constant(1)
        var contentOffset: Binding<CGPoint> = .constant(.zero)
        var pointCount: Binding<Int> = .constant(0)
        var base: CGFloat = 1

        /// 把画布内部 zoom/offset 回传给 SwiftUI，背景层套用相同变换。
        func report(_ canvas: PKCanvasView) {
            self.totalZoom.wrappedValue = canvas.zoomScale
            self.contentOffset.wrappedValue = canvas.contentOffset
        }

        // PKCanvasView 内部绘图 view 是第一个 subview，显式返回以恢复捏合缩放。
        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            scrollView.subviews.first
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            if let canvas = scrollView as? PKCanvasView { self.report(canvas) }
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            if let canvas = scrollView as? PKCanvasView { self.report(canvas) }
        }

        /// 笔画变化：只统计笔划数供取证；PoC 不落盘、不烘焙、不做几何归一。
        /// 用 strokes.count（连续点 Path.count 需较新 SDK，PoC 不依赖它以免编译风险）。
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            self.pointCount.wrappedValue = canvasView.drawing.strokes.count
            self.report(canvasView)
        }
    }
}

// MARK: - PoC 背景层（与画布同变换）

/// 红色边框 + 十字 + 网格的背景，按逻辑画布尺寸布局，
/// 再由父层套用 scaleEffect(totalZoom) + offset(-contentOffset)，与笔迹精确对齐。
private struct PoCBackground: View {
    let logical: CGSize
    /// 父层 scaleEffect 会放大线宽，这里按总缩放反向补偿，保持屏幕上线宽恒定便于观察对齐。
    let totalZoom: CGFloat

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let stroke = 1 / max(self.totalZoom, 0.001)
            ZStack {
                // 边框：用于判断整页是否与笔迹对齐。
                Rectangle()
                    .stroke(Color.red.opacity(0.9), lineWidth: 2 * stroke)
                // 中心十字：判断原点对齐。
                Path { p in
                    p.move(to: CGPoint(x: w / 2, y: 0))
                    p.addLine(to: CGPoint(x: w / 2, y: h))
                    p.move(to: CGPoint(x: 0, y: h / 2))
                    p.addLine(to: CGPoint(x: w, y: h / 2))
                }
                .stroke(Color.blue.opacity(0.5), lineWidth: stroke)
                // 四分之一网格：放大后判断线宽/间距是否等比。
                Path { p in
                    for i in 1..<4 {
                        let x = w * CGFloat(i) / 4
                        let y = h * CGFloat(i) / 4
                        p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: h))
                        p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: w, y: y))
                    }
                }
                .stroke(Color.gray.opacity(0.35), lineWidth: stroke)
            }
        }
    }
}

// MARK: - PoC 根视图

struct ZoomPoCView: View {
    @State private var drawing = PKDrawing()
    @State private var totalZoom: CGFloat = 1
    @State private var contentOffset: CGPoint = .zero
    @State private var pointCount: Int = 0

    private let logical = PoCGeometry.logicalCanvas

    var body: some View {
        GeometryReader { geo in
            let vs = geo.size
            ZStack(alignment: .topLeading) {
                // 背景层：逻辑画布尺寸 → 套用总缩放 + 负偏移，与画布内容坐标同变换。
                PoCBackground(logical: self.logical, totalZoom: self.totalZoom)
                    .frame(width: self.logical.width, height: self.logical.height)
                    .scaleEffect(self.totalZoom, anchor: .topLeading)
                    .offset(x: -self.contentOffset.x, y: -self.contentOffset.y)
                    .allowsHitTesting(false)

                // 画布：drawing 恒为页面点坐标；base×user 全在 zoomScale 上。
                PoCCanvas(
                    drawing: self.$drawing,
                    viewSize: vs,
                    totalZoom: self.$totalZoom,
                    contentOffset: self.$contentOffset,
                    pointCount: self.$pointCount
                )

                // 取证信息条：旋转/捏合时抓数。
                VStack(alignment: .leading, spacing: 2) {
                    Text("P1 PoC · 页面点坐标 + zoomScale").font(.caption).bold()
                    Text(String(format: "base=%.3f  total=%.3f  user=%.2f",
                                PoCGeometry.baseZoom(viewSize: vs), self.totalZoom,
                                self.totalZoom / max(PoCGeometry.baseZoom(viewSize: vs), 0.001)))
                        .font(.caption2)
                    Text(String(format: "offset=(%.1f, %.1f)  pts=%d  logical=%.0f×%.0f",
                                self.contentOffset.x, self.contentOffset.y, self.pointCount,
                                self.logical.width, self.logical.height))
                        .font(.caption2)
                }
                .padding(6)
                .background(Color.black.opacity(0.55))
                .foregroundColor(.white)
                .cornerRadius(6)
                .padding(8)
                .allowsHitTesting(false)
            }
            .frame(width: vs.width, height: vs.height)
            .clipped()
        }
    }
}

// MARK: - Preview

struct ZoomPoCView_Previews: PreviewProvider {
    static var previews: some View {
        ZoomPoCView()
    }
}
