import SwiftUI
import PencilKit
import UIKit

/// PencilKit 画布的 SwiftUI 包装（防丢失版）。
/// 关键：coordinator 自己持有 save 闭包（创建时快照，稳定），
/// 并在 dismantleUIView（退出/换页销毁）时强制落盘，杜绝笔迹丢失。
struct InkCanvasView: UIViewRepresentable {
    let pageID: UUID
    let config: PenConfig
    let bridge: CanvasBridge
    /// 由 SwiftUI GeometryReader 提供的画布显示尺寸（point）。布局即有值，
    /// 用于跨设备笔迹坐标归一化的目标尺寸，避免依赖 updateUIView 时 bounds 可能为零。
    let displaySize: CGSize
    /// 笔迹变化时回调（保存），由父视图传入；coordinator 持有稳定快照。
    /// canvasSize 为编辑时画布逻辑尺寸，供导出时精确复刻布局对齐笔迹与底图。
    let onSave: (PKDrawing, UUID, CGSize) -> Void
    /// 加载当前页笔迹（原始坐标，供创建时建立撤销基线）。
    let load: (UUID) -> PKDrawing
    /// 跨设备兼容加载：拿到布局后的真实画布尺寸，把原始坐标映射/平移到当前画布。
    /// 只在首次布局完成后调用一次（coordinator 内去重），避免重复叠加变换。
    var loadFitted: ((UUID, CGSize) -> PKDrawing)? = nil
    /// 仅编辑期（笔画发生变化）回调：用于让缩略图缓存失效。
    /// 关键约束：销毁期（dismantleUIView）绝不调用它，避免在 SwiftUI 销毁视图图时
    /// 写 @Published 触发 AttributeGraph 独占访问冲突而闪退。
    var onInkChanged: ((UUID) -> Void)? = nil
    /// 套索模式开启时禁用画布绘制（由上层覆盖套索手势层）。
    var lassoActive: Bool = false
    /// 双指左右滑动翻页回调：+1 下一页、-1 上一页。单指留给 PencilKit 手写。
    var onPageSwipe: ((Int) -> Void)? = nil
    /// 双指捏合整页缩放：1x~4x（PencilKit 原生 scroll zoom，笔迹坐标不变）。
    var zoomEnabled: Bool = true
    /// 复位缩放令牌：父视图递增此值将画布缩放回 1x。
    var resetZoomToken: Int = 0
    /// 缩放/平移同步回调：把画布内部 zoom 视图的缩放倍率与视觉原点回传给父视图，
    /// 供纸型背景、文档底图、文字层套用同一变换，实现"整页"一起缩放。
    /// 两个参数均在编辑期主线程触发，不涉及销毁期状态写入。
    var onZoom: ((CGFloat, CGPoint) -> Void)? = nil

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        // 从磁盘加载本页笔迹——以 pageID 为准，不依赖外部 @State。
        // v2.33：跨设备归一化前移到创建阶段同步完成。GeometryReader 的 displaySize
        // 在视图构建时已有效；在这里做可彻底避开 updateUIView 的时序竞态（前几版失效根因）。
        let raw = self.load(self.pageID)
        let initial: PKDrawing
        if let fit = self.loadFitted, self.displaySize.width > 4, self.displaySize.height > 4 {
            let fitted = fit(self.pageID, self.displaySize)
            initial = fitted
            // 归一化确实改变了笔迹 → 立即用同一尺寸配对落盘，自愈污染，杜绝二次错位。
            if fitted.dataRepresentation() != raw.dataRepresentation() {
                self.onSave(fitted, self.pageID, self.displaySize)
            }
            // 创建阶段已完成归一化，updateUIView 无需再做。
            context.coordinator.didFitDrawing = true
        } else {
            initial = raw
        }
        canvas.drawing = initial
        // 手形浏览态：.pencilOnly 让手指触摸不产生笔迹，仅用于滚动/平移/翻页；
        // Apple Pencil 仍可直接书写。书写工具态：.anyInput 手指与 Pencil 均可写。
        canvas.drawingPolicy = (self.config.kind == .hand) ? .pencilOnly : .anyInput
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.tool = self.config.makeTool()
        canvas.delegate = context.coordinator
        canvas.alwaysBounceVertical = false
        canvas.bouncesZoom = false
        // 整页自由缩放：PencilKit 作为 UIScrollView 原生支持 pinch zoom，
        // 缩放只改变显示，PKDrawing 存的坐标与 onSave 的 bounds.size 均不变，
        // 因此不影响导出对齐与笔迹落盘。
        canvas.isScrollEnabled = self.zoomEnabled
        canvas.minimumZoomScale = self.zoomEnabled ? 1.0 : 1.0
        canvas.maximumZoomScale = self.zoomEnabled ? 4.0 : 1.0
        context.coordinator.lastResetToken = self.resetZoomToken
        context.coordinator.lastConfig = self.config
        // 注入落盘回调：供套索/插入等程序化改动复用同一保存路径。
        let pageID = self.pageID
        let save = self.onSave
        self.bridge.saveHook = { drawing in
            save(drawing, pageID, canvas.bounds.size)
        }
        // 建立该页撤销基线：加载的笔迹作为起点，不进入撤销栈；历史按 pageID 隔离。
        self.bridge.attach(canvas, pageID: self.pageID, initial: initial)
        canvas.isUserInteractionEnabled = !self.lassoActive
        // 双指滑动翻页：通过 delegate 的 shouldBegin 判定触点数，单指完全留给手写。
        let pan = UIPanGestureRecognizer(target: context.coordinator,
                                         action: #selector(Coordinator.handleTwoFingerPan(_:)))
        pan.delegate = context.coordinator
        canvas.addGestureRecognizer(pan)
        context.coordinator.onPageSwipe = self.onPageSwipe
        context.coordinator.onInkChanged = self.onInkChanged
        context.coordinator.onZoom = self.onZoom
        context.coordinator.loadFitted = self.loadFitted
        // 手形模式：单指即可触发翻页手势（此时画布不绘制，无冲突）；书写模式仍要求双指。
        context.coordinator.handMode = (self.config.kind == .hand)
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        // 跨设备坐标归一化：布局完成后画布尺寸才有效。首次拿到有效尺寸时，把从备份恢复的
        // 「录制画布坐标系」笔迹一次性映射到当前画布，重新贴合等比铺满的底图。
        // 关键（v2.33）：尺寸源必须用 GeometryReader 给的 displaySize——canvas.bounds 在
        // PencilKit 里会随 zoomScale/contentSize 变化，不可靠，这正是 v2.32 失效的根因。
        // 归一化后立即用「同一尺寸」配对落盘，使下次加载读到已归一化的小坐标笔迹，自愈。
        let targetSize = self.displaySize.width > 4 ? self.displaySize : CGSize.zero
        if !context.coordinator.didFitDrawing,
           let fit = context.coordinator.loadFitted,
           targetSize.width > 4, targetSize.height > 4 {
            context.coordinator.didFitDrawing = true
            let fitted = fit(self.pageID, targetSize)
            // 仅当归一化确实改变了笔迹时才替换/落盘，保证同设备笔记零副作用。
            if fitted.dataRepresentation() != canvas.drawing.dataRepresentation() {
                canvas.drawing = fitted
                // 撤销基线同步为归一化后的笔迹（不清空该页既有 undo 历史）。
                self.bridge.attach(canvas, pageID: self.pageID, initial: fitted)
                // 立即配对落盘：归一化后的笔迹 + 当前 displaySize，自愈，杜绝二次错位。
                context.coordinator.save(fitted, targetSize)
            }
        }

        // 仅在工具配置变化时换笔；绝不在这里回写 drawing（避免覆盖用户笔迹）。
        if context.coordinator.lastConfig != self.config {
            canvas.tool = self.config.makeTool()
            // 手形↔书写切换时同步绘制策略：手形态手指不画，书写态手指可画。
            canvas.drawingPolicy = (self.config.kind == .hand) ? .pencilOnly : .anyInput
            context.coordinator.lastConfig = self.config
        }
        // 套索模式切换：禁用/恢复画布交互，避免套索手势与手写冲突。
        if canvas.isUserInteractionEnabled == self.lassoActive {
            canvas.isUserInteractionEnabled = !self.lassoActive
        }
        // 复位缩放：令牌变化时把画布缩放动画回 1x。
        if context.coordinator.lastResetToken != self.resetZoomToken {
            context.coordinator.lastResetToken = self.resetZoomToken
            canvas.setZoomScale(1.0, animated: true)
        }
        context.coordinator.onPageSwipe = self.onPageSwipe
        context.coordinator.onInkChanged = self.onInkChanged
        context.coordinator.onZoom = self.onZoom
        context.coordinator.handMode = (self.config.kind == .hand)
    }

    /// 视图销毁（退出编辑器 / 换页）时强制保存最终笔迹 —— 防丢失核心。
    /// 注意：此处只做纯文件保存 + 断开弱引用，绝不修改任何 @Published 状态，
    /// 否则会在 SwiftUI 销毁视图的过程中触发 AttributeGraph 更新而闪退。
    static func dismantleUIView(_ canvas: PKCanvasView, coordinator: Coordinator) {
        coordinator.save(canvas.drawing, canvas.bounds.size)
        // 带画布身份校验：只断开当前正绑定的画布，避免换页时旧画布误清新画布引用。
        coordinator.bridge.detachQuietly(canvas)
    }

    func makeCoordinator() -> Coordinator {
        // 只捕获局部值：不捕获 self（InkCanvasView），否则会经 self 的其它闭包属性
        // 间接持有 EditorView，在销毁期形成潜在的 @Published 访问链。
        let pageID = self.pageID
        let onSave = self.onSave
        return Coordinator(pageID: pageID, bridge: self.bridge,
                           save: { drawing, size in onSave(drawing, pageID, size) })
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate, UIGestureRecognizerDelegate {
        let pageID: UUID
        let bridge: CanvasBridge
        let save: (PKDrawing, CGSize) -> Void
        var lastConfig: PenConfig?
        var onPageSwipe: ((Int) -> Void)?
        var onInkChanged: ((UUID) -> Void)?
        var onZoom: ((CGFloat, CGPoint) -> Void)?
        var loadFitted: ((UUID, CGSize) -> PKDrawing)?
        /// 跨设备归一化只做一次，避免 updateUIView 多次触发时重复叠加变换。
        var didFitDrawing = false
        var lastResetToken: Int = 0
        /// 手形浏览模式：单指滑动画布不绘制，可用于翻页/平移；书写模式要求双指翻页。
        var handMode: Bool = false

        init(pageID: UUID, bridge: CanvasBridge, save: @escaping (PKDrawing, CGSize) -> Void) {
            self.pageID = pageID
            self.bridge = bridge
            self.save = save
        }

        /// 每次笔画变化：立即保存（防丢失）+ 记入撤销栈。
        /// 缩略图失效只在这里（编辑期）触发，销毁期绝不触碰 @Published。
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            self.save(canvasView.drawing, canvasView.bounds.size)
            self.bridge.recordChange(canvasView.drawing)
            self.onInkChanged?(self.pageID)
        }

        // MARK: - 缩放
        // PKCanvasView 是 UIScrollView 子类，但其内部接管了 viewForZooming(in:)，
        // 一旦我们把 delegate 换成自己的 Coordinator，就覆盖了内部实现，导致
        // 捏合缩放失效。这里显式返回承载笔迹的内部 subview，恢复原生 zoom。
        // 注意：PKCanvasView 内部绘图 view 就是它的第一个 subview（系统私有类）。
        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            scrollView.subviews.first
        }

        /// 缩放或平移时，把内部 zoom 视图相对画布可视区域的实时几何回传，
        /// 供 SwiftUI 背景层套用完全相同的变换，确保纸型/底图/文字与笔迹对齐。
        private func reportZoom(_ scrollView: UIScrollView) {
            guard let zoomed = scrollView.subviews.first else { return }
            // zoomed.frame 是 zoom 视图在 scrollView 内容坐标系中的 frame（已含变换）。
            // 相对可视区域左上角：origin = zoomed.frame.origin - contentOffset。
            let origin = CGPoint(x: zoomed.frame.origin.x - scrollView.contentOffset.x,
                                 y: zoomed.frame.origin.y - scrollView.contentOffset.y)
            self.onZoom?(scrollView.zoomScale, origin)
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            self.reportZoom(scrollView)
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            // zoomScale==1 时也会有 didScroll（如复位动画），同样需要同步以复位背景。
            self.reportZoom(scrollView)
        }

        /// 允许双指翻页手势与 PencilKit 自身手势共存。
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }

        /// 翻页手势的启动条件：
        /// - 书写模式：仅双指（单指交给 PencilKit 手写）。
        /// - 手形模式：单指即可（此时画布无工具、不绘制，单指用于翻页/平移）。
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer is UIPanGestureRecognizer else { return true }
            if self.handMode { return true }
            return gestureRecognizer.numberOfTouches >= 2
        }

        /// 双指水平滑动翻页：阈值与方向判定与旧逻辑一致。
        /// 放大状态（zoomScale>1）下让位给原生平移，不翻页，避免缩放后误触翻页。
        @objc func handleTwoFingerPan(_ pan: UIPanGestureRecognizer) {
            guard pan.state == .ended, let view = pan.view else { return }
            let canvas = view as? PKCanvasView
            if let canvas, canvas.zoomScale > 1.01 { return }
            let d = pan.translation(in: view)
            guard abs(d.x) > 70, abs(d.x) > abs(d.y) * 1.5 else { return }
            self.onPageSwipe?(d.x < 0 ? 1 : -1)
        }
    }
}
