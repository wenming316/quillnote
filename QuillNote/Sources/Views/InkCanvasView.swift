import SwiftUI
import PencilKit
import UIKit

/// 系统画笔模式专用画布：必须等画布真正加入 window 后才能申请第一响应者，
/// 否则 makeUIView 阶段 canvas 尚未上树，becomeFirstResponder() 会失败，
/// 系统工具条（PKToolPicker）就不会显示。didMoveToWindow 是可靠的时机。
final class PickerAwareCanvas: PKCanvasView {
    var wantsFirstResponderOnWindow = false
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if self.window != nil, self.wantsFirstResponderOnWindow {
            self.becomeFirstResponder()
        }
    }
}

/// PencilKit 画布的 SwiftUI 包装（v3.40 坐标架构主迁移版）。
///
/// 关键不变量（与 P1 PoC 真机验证结论完全同构）：
/// - `canvas.drawing` 恒持页面点坐标（逻辑画布，长边 1400），永不烘焙、永不 toDevice；
/// - 设备适配与捏合全部由 `zoomScale = base × user` + `contentOffset` 承担：
///   `base = min(displaySize / logicalCanvas)`，`contentSize = logicalCanvas`；
/// - 尺寸变化（旋转/分屏/缩略栏开关）只调 `applyViewport` 重排 viewport，
///   **不 save、不重建撤销栈、不动 drawing**，线宽由 PencilKit 按 zoomScale 重光栅化保证等比；
/// - `onZoom` 回传总缩放与负 contentOffset，背景/文字/图片/套索统一在同一逻辑坐标空间同变换。
///
/// coordinator 自己持有 save 闭包（创建时快照，稳定），
/// 并在 dismantleUIView（退出/换页销毁）时强制落盘，杜绝笔迹丢失。
struct InkCanvasView: UIViewRepresentable {
    let pageID: UUID
    let config: PenConfig
    let bridge: CanvasBridge
    /// 由 SwiftUI GeometryReader 提供的画布显示尺寸（point，即纸张 docFrame 尺寸）。
    let displaySize: CGSize
    /// 底图宽高比（w/h）；文档/图片页传实际比例，空白页传纸张比例。
    let backgroundAspect: CGFloat?
    /// 逻辑画布尺寸（页面点，长边 1400，比例 = backgroundAspect）。
    var logicalSize: CGSize { InkStore.logicalCanvasSize(backgroundAspect: self.backgroundAspect) }
    /// base = 把逻辑画布等比 fit 进显示尺寸所需的缩放（device 适配倍率）。
    static func baseZoom(logical: CGSize, display: CGSize) -> CGFloat {
        guard logical.width > 4, logical.height > 4, display.width > 4, display.height > 4 else { return 1 }
        return min(display.width / logical.width, display.height / logical.height)
    }
    /// 笔迹变化时回调（保存），由父视图传入；coordinator 持有稳定快照。
    /// v3.40：传入的 drawing 已是逻辑坐标，InkStore.save 直接写盘、不再做归一化。
    let onSave: (PKDrawing, UUID, CGSize, CGFloat?) -> Void
    /// 加载当前页笔迹：直接返回逻辑坐标（含 schema<2 旧数据一次性迁移）。
    let load: (UUID) -> PKDrawing
    /// 仅编辑期（笔画发生变化）回调：用于让缩略图缓存失效。
    /// 关键约束：销毁期（dismantleUIView）绝不调用它，避免在 SwiftUI 销毁视图图时
    /// 写 @Published 触发 AttributeGraph 独占访问冲突而闪退。
    var onInkChanged: ((UUID) -> Void)? = nil
    /// 套索模式开启时禁用画布绘制（由上层覆盖套索手势层）。
    var lassoActive: Bool = false
    /// 双指左右滑动翻页回调：+1 下一页、-1 上一页。单指留给 PencilKit 手写。
    var onPageSwipe: ((Int) -> Void)? = nil
    /// 整页缩放的最大倍率。原先硬编码 4 倍，按需求逐步放宽（20 → 100 → 150）。
    /// 取值需有限（UIScrollView 的 contentSize 会随倍率放大，无限大会导致渲染/内存异常），
    /// 150 倍足以放大表格小字等细节；如需再放宽只改这里一处。
    static let maxZoomScale: CGFloat = 150.0

    /// 双指捏合整页缩放：1x~maxZoomScale（PencilKit 原生 scroll zoom，笔迹坐标不变）。
    var zoomEnabled: Bool = true
    /// 系统画笔模式：true 时由系统 PKToolPicker 管理工具与压感（原生墨水），
    /// 不再用 config.makeTool() 覆盖 canvas.tool；false 时用自研 InkToolbar 配置。
    var systemToolMode: Bool = false
    /// v3.33：是否处于「手形浏览态」。手形浏览只在经典笔模式存在：
    /// 系统笔模式下恒为 false —— 不论经典笔此前选的是手形还是其它画笔，
    /// 切到系统笔后都让所有系统画笔生效（drawingPolicy=.anyInput、单指可画、双指翻页）。
    private var usesHandBrowse: Bool { !self.systemToolMode && self.config.kind == .hand }
    /// 复位缩放令牌：父视图递增此值将画布缩放回 1x。
    var resetZoomToken: Int = 0
    /// 缩放/平移同步回调：把画布内部 zoom 视图的缩放倍率与视觉原点回传给父视图，
    /// 供纸型背景、文档底图、文字层套用同一变换，实现"整页"一起缩放。
    /// 两个参数均在编辑期主线程触发，不涉及销毁期状态写入。
    var onZoom: ((CGFloat, CGPoint) -> Void)? = nil

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PickerAwareCanvas()
        let coord = context.coordinator
        let logical = self.logicalSize
        let base = Self.baseZoom(logical: logical, display: self.displaySize)
        // 尺寸/逻辑基准快照交给 coordinator，供 applyViewport 与 onZoom 使用。
        coord.displaySize = self.displaySize
        coord.backgroundAspect = self.backgroundAspect
        coord.logicalSize = logical
        coord.base = base
        self.bridge.currentDisplaySize = self.displaySize

        // v3.40：直接加载页面点坐标，绝不 toDevice 烘焙。
        canvas.drawing = self.load(self.pageID)
        // 逻辑画布作为 contentSize，设备适配 + 捏合全在 zoomScale 上承载。
        canvas.contentSize = logical
        canvas.minimumZoomScale = base
        canvas.maximumZoomScale = base * Self.maxZoomScale
        canvas.zoomScale = base
        // 画布铺满整块可用区，用对称 contentInset 让逻辑纸张在视觉上居中
        // （等效于 docFrame 的位置），这样捏合/落笔在整块画布上都可用，
        // 长表格页也不会被裁成一条窄带。reportZoom 的 origin 已含此居中偏移。
        let padX = max(0, (self.displaySize.width - logical.width * base) / 2)
        let padY = max(0, (self.displaySize.height - logical.height * base) / 2)
        canvas.contentInset = UIEdgeInsets(top: padY, left: padX, bottom: padY, right: padX)
        // 手形浏览态：.pencilOnly 让手指触摸不产生笔迹，仅用于滚动/平移/翻页；
        // Apple Pencil 仍可直接书写。书写工具态：.anyInput 手指与 Pencil 均可写。
        // v3.33：手形浏览只在经典笔模式生效（usesHandBrowse 已含 !systemToolMode）。
        // 系统笔模式下恒为 .anyInput —— 不论经典笔此前选的是什么工具，所有系统画笔都生效。
        canvas.drawingPolicy = self.usesHandBrowse ? .pencilOnly : .anyInput
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        // 显式裁剪：放大后 UIScrollView 内容不得溢出画布区域，避免覆盖/拦截左侧缩略栏的触摸。
        canvas.clipsToBounds = true
        // 系统画笔模式：工具由 PKToolPicker 管理，不施加自研 config；
        // 经典模式：套用自研配置。
        if self.systemToolMode {
            coord.systemMode = true
            Coordinator.systemPicker.setVisible(true, forFirstResponder: canvas)
            Coordinator.systemPicker.addObserver(canvas)
            // 画布此刻尚未加入 window，申请第一响应者会失败；交由 didMoveToWindow  reliable 触发。
            (canvas as? PickerAwareCanvas)?.wantsFirstResponderOnWindow = true
        } else {
            canvas.tool = self.config.makeTool()
        }
        canvas.delegate = context.coordinator
        canvas.alwaysBounceVertical = false
        canvas.bouncesZoom = false
        // 整页自由缩放：PencilKit 作为 UIScrollView 原生支持 pinch zoom，
        // 缩放只改变显示，PKDrawing 存的坐标与落盘尺寸均不变，
        // 因此不影响导出对齐与笔迹落盘。
        canvas.isScrollEnabled = self.zoomEnabled
        if !self.zoomEnabled {
            canvas.minimumZoomScale = base
            canvas.maximumZoomScale = base
        }
        coord.lastResetToken = self.resetZoomToken
        coord.lastConfig = self.config
        // 注入落盘回调：供套索/插入等程序化改动复用同一保存路径（携带可靠尺寸+比例）。
        self.bridge.saveHook = { drawing in coord.save(drawing) }
        // 建立该页撤销基线：加载的笔迹作为起点，不进入撤销栈；历史按 pageID 隔离。
        // v3.31：基线取画布真实回读值（attach 内部读 canvas.drawing），
        // 不用外部构造的 drawing —— PencilKit 会内部归一化，只有回读值才与画布一致。
        self.bridge.attach(canvas, pageID: self.pageID)
        canvas.isUserInteractionEnabled = !self.lassoActive
        // 双指滑动翻页：通过 delegate 的 shouldBegin 判定触点数，单指完全留给手写。
        let pan = UIPanGestureRecognizer(target: coord,
                                         action: #selector(Coordinator.handleTwoFingerPan(_:)))
        pan.delegate = coord
        canvas.addGestureRecognizer(pan)
        coord.onPageSwipe = self.onPageSwipe
        coord.onInkChanged = self.onInkChanged
        coord.onZoom = self.onZoom
        // 手形模式：单指即可触发翻页手势（此时画布不绘制，无冲突）；书写模式仍要求双指。
        // v3.33：系统笔模式恒为 false（单指留给绘制、双指翻页），手形浏览只属经典笔模式。
        coord.handMode = self.usesHandBrowse
        // v3.40：初始 zoomScale=base（≠1），必须主动回传一次让装饰层首帧即对齐，
        // 否则会等用户捏合才触发 reportZoom，期间背景/文字/图片按 scale=1 错位。
        coord.reportZoom(canvas)
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        let coord = context.coordinator
        // v3.40 核心：尺寸/比例变化（缩略栏开关、旋转、分屏、窗口尺寸变化）只重排 viewport。
        // drawing 恒为页面点坐标，不随尺寸改变，因此：
        //  - 不 save（磁盘永不被尺寸变化改写，幂等）；
        //  - 不 remap / 不写 canvas.drawing（PencilKit 按 zoomScale 自动重光栅化）；
        //  - 不 forgetPage / 不 attach（撤销栈里也是页面点坐标，永远有效）。
        coord.applyViewport(canvas, displaySize: self.displaySize,
                            aspect: self.backgroundAspect)
        if self.displaySize.width > 4 { self.bridge.currentDisplaySize = self.displaySize }

        // 模式切换：经典 ↔ 系统画笔。
        if coord.systemMode != self.systemToolMode {
            coord.systemMode = self.systemToolMode
            if self.systemToolMode {
                // 切到系统画笔：显示系统工具条、关联此画布。
                // 此时画布已在 window 中，可直接申请第一响应者。
                Coordinator.systemPicker.setVisible(true, forFirstResponder: canvas)
                Coordinator.systemPicker.addObserver(canvas)
                canvas.becomeFirstResponder()
                (canvas as? PickerAwareCanvas)?.wantsFirstResponderOnWindow = true
                // v3.33：系统笔模式一律 .anyInput，不论经典笔此前选的是手形还是其它画笔，
                // 所有系统画笔都生效（手指触摸可绘制）。手形浏览态只属于经典笔模式。
                canvas.drawingPolicy = .anyInput
            } else {
                // 切回经典：隐藏系统工具条、移除观察，恢复自研工具配置。
                (canvas as? PickerAwareCanvas)?.wantsFirstResponderOnWindow = false
                Coordinator.systemPicker.removeObserver(canvas)
                Coordinator.systemPicker.setVisible(false, forFirstResponder: canvas)
                canvas.tool = self.config.makeTool()
                canvas.drawingPolicy = self.usesHandBrowse ? .pencilOnly : .anyInput
                coord.lastConfig = self.config
            }
        }
        // 仅在工具配置变化时换笔；绝不在这里回写 drawing（避免覆盖用户笔迹）。
        // 系统画笔模式下完全跳过，避免覆盖用户刚在系统工具条选好的笔。
        if !self.systemToolMode && coord.lastConfig != self.config {
            canvas.tool = self.config.makeTool()
            canvas.drawingPolicy = self.usesHandBrowse ? .pencilOnly : .anyInput
            coord.lastConfig = self.config
        }
        // 套索模式切换：禁用/恢复画布交互，避免套索手势与手写冲突。
        if canvas.isUserInteractionEnabled == self.lassoActive {
            canvas.isUserInteractionEnabled = !self.lassoActive
        }
        // 复位缩放：令牌变化时把画布缩放动画回 base（整页 fit 态 = user 1.0）。
        if coord.lastResetToken != self.resetZoomToken {
            coord.lastResetToken = self.resetZoomToken
            canvas.setZoomScale(coord.base, animated: true)
        }
        coord.onPageSwipe = self.onPageSwipe
        coord.onInkChanged = self.onInkChanged
        coord.onZoom = self.onZoom
        coord.handMode = self.usesHandBrowse
    }

    /// 视图销毁（退出编辑器 / 换页）时强制保存最终笔迹 —— 防丢失核心。
    /// 注意：此处只做纯文件保存 + 断开弱引用，绝不修改任何 @Published 状态，
    /// 否则会在 SwiftUI 销毁视图的过程中触发 AttributeGraph 更新而闪退。
    static func dismantleUIView(_ canvas: PKCanvasView, coordinator: Coordinator) {
        // v3.28：固化状态切换中，旧画布的 drawing 属于旧态，禁止落盘覆盖刚恢复的数据。
        // 用"消费一次"的方式复位标志，避免影响下一块画布。
        if coordinator.bridge.discardCurrentCanvasSaveOnDismantle {
            coordinator.bridge.discardCurrentCanvasSaveOnDismantle = false
        } else {
            coordinator.save(canvas.drawing)
        }
        // 系统画笔模式：移除该画布的观察；工具条本身保留单例，由下一页绑定。
        // 只操作 UIKit 对象，不触碰任何 SwiftUI 状态，避免销毁期 AttributeGraph 冲突。
        if coordinator.systemMode {
            Coordinator.systemPicker.removeObserver(canvas)
        }
        // 带画布身份校验：只断开当前正绑定的画布，避免换页时旧画布误清新画布引用。
        coordinator.bridge.detachQuietly(canvas)
    }

    func makeCoordinator() -> Coordinator {
        // 只捕获局部值：不捕获 self（InkCanvasView），否则会经 self 的其它闭包属性
        // 间接持有 EditorView，在销毁期形成潜在的 @Published 访问链。
        let pageID = self.pageID
        let onSave = self.onSave
        return Coordinator(pageID: pageID, bridge: self.bridge,
                           saveToStore: { drawing, pid, size, aspect in
                               onSave(drawing, pid, size, aspect)
                           })
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate, UIGestureRecognizerDelegate {
        /// 系统画笔工具条：全 App 单例（每 window 一个即可，随第一响应者切换绑定画布）。
        /// 用 static 而非实例，避免换页/多画布时反复创建工具条导致浮层叠加。
        static let systemPicker: PKToolPicker = PKToolPicker()
        /// 当前画布是否处于系统画笔模式（用于 updateUIView 检测模式切换）。
        var systemMode: Bool = false

        let pageID: UUID
        let bridge: CanvasBridge
        /// 注入的磁盘保存：把「逻辑坐标笔迹 + 尺寸 + 底图比例」交给 InkStore 直接写盘。
        let saveToStore: (PKDrawing, UUID, CGSize, CGFloat?) -> Void
        /// 尺寸/比例/逻辑画布/base 快照，供 applyViewport 与 onZoom 使用。
        var displaySize: CGSize = .zero
        var backgroundAspect: CGFloat? = nil
        var logicalSize: CGSize = InkStore.logicalCanvasSize(backgroundAspect: nil)
        var base: CGFloat = 1
        var lastConfig: PenConfig?
        var onPageSwipe: ((Int) -> Void)?
        var onInkChanged: ((UUID) -> Void)?
        var onZoom: ((CGFloat, CGPoint) -> Void)?
        /// reportZoom 节流缓存：仅在总缩放/原点实质变化时才回写 @State，
        /// 避免 SwiftUI 重绘→updateUIView→reportZoom→重绘的无谓循环打断手势。
        var lastReportedZoom: CGFloat = -1
        var lastReportedOrigin: CGPoint = CGPoint(x: -1e6, y: -1e6)
        var lastResetToken: Int = 0
        /// 手形浏览模式：单指滑动画布不绘制，可用于翻页/平移；书写模式要求双指翻页。
        var handMode: Bool = false

        init(pageID: UUID, bridge: CanvasBridge,
             saveToStore: @escaping (PKDrawing, UUID, CGSize, CGFloat?) -> Void) {
            self.pageID = pageID
            self.bridge = bridge
            self.saveToStore = saveToStore
        }

        /// 统一保存入口：所有路径（编辑期/程序化/销毁）都直接写逻辑坐标。
        func save(_ drawing: PKDrawing) {
            self.saveToStore(drawing, self.pageID, self.displaySize, self.backgroundAspect)
        }

        /// v3.40 尺寸变化的唯一反应：重排 viewport，保持用户捏合倍率 user 不变。
        /// 关键：只在 base 实质变化（旋转/分屏/缩略栏开关）时才写 zoomScale；
        /// 普通重绘（含 onZoom 回写 @State 触发的 updateUIView）绝不写 zoomScale，
        /// 否则会不断打断 PencilKit 原生捏合手势与触摸，导致「不能缩放 / 画笔失灵」。
        /// 绝不碰 drawing、不 save、不重建撤销栈。
        func applyViewport(_ canvas: PKCanvasView, displaySize: CGSize,
                           aspect: CGFloat?) {
            self.displaySize = displaySize
            self.backgroundAspect = aspect
            let logical = InkStore.logicalCanvasSize(backgroundAspect: aspect)
            let newBase = InkCanvasView.baseZoom(logical: logical, display: displaySize)
            let oldBase = self.base > 0 ? self.base : newBase
            let baseChanged = abs(newBase - oldBase) > 0.0001
            self.logicalSize = logical
            self.base = newBase
            if abs(canvas.contentSize.width - logical.width) > 0.5 ||
               abs(canvas.contentSize.height - logical.height) > 0.5 {
                canvas.contentSize = logical
            }
            // 对称 contentInset 让纸张在铺满的画布中居中；随尺寸变化同步更新。
            let padX = max(0, (displaySize.width - logical.width * newBase) / 2)
            let padY = max(0, (displaySize.height - logical.height * newBase) / 2)
            let inset = UIEdgeInsets(top: padY, left: padX, bottom: padY, right: padX)
            if abs(canvas.contentInset.top - padY) > 0.5 ||
               abs(canvas.contentInset.left - padX) > 0.5 {
                canvas.contentInset = inset
            }
            // 仅在 base 变化或上下界未同步时才重设缩放区间/倍率，避免干扰原生手势。
            if baseChanged || abs(canvas.minimumZoomScale - newBase) > 0.0001 {
                // 保留用户当前捏合倍率 user = zoomScale / oldBase。
                let user = canvas.zoomScale > 0 ? (canvas.zoomScale / oldBase) : 1
                canvas.minimumZoomScale = newBase
                canvas.maximumZoomScale = newBase * InkCanvasView.maxZoomScale
                let target = newBase * max(1, min(user, InkCanvasView.maxZoomScale))
                if abs(canvas.zoomScale - target) > 0.0001 {
                    canvas.zoomScale = target
                }
            }
            self.reportZoom(canvas)
        }

        /// 每次笔画变化：立即保存（防丢失）+ 记入撤销栈。
        /// 缩略图失效只在这里（编辑期）触发，销毁期绝不触碰 @Published。
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            // 落盘由 coordinator 直接完成（可靠，不依赖 bridge.saveHook 的注入时机）。
            self.save(canvasView.drawing)
            // v3.28：历史记录走带去重的方法，避免撤销/重做/清空的 drawing 被误记为新笔画。
            self.bridge.handleDrawingChange()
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
        func reportZoom(_ scrollView: UIScrollView) {
            // zoomed.frame 是 zoom 视图在 scrollView 内容坐标系中的 frame（已含变换）。
            // 相对可视区域左上角：origin = zoomed.frame.origin - contentOffset。
            // makeUIView 阶段 subviews 可能尚未就绪，此时退回 (0,0) - contentOffset，
            // 确保初始 base 缩放仍被回传（v3.40 首帧装饰层对齐依赖此值）。
            let zoomedOrigin = scrollView.subviews.first?.frame.origin ?? .zero
            let origin = CGPoint(x: zoomedOrigin.x - scrollView.contentOffset.x,
                                 y: zoomedOrigin.y - scrollView.contentOffset.y)
            let scale = scrollView.zoomScale
            guard abs(scale - self.lastReportedZoom) > 0.0001 ||
                  abs(origin.x - self.lastReportedOrigin.x) > 0.1 ||
                  abs(origin.y - self.lastReportedOrigin.y) > 0.1 else { return }
            self.lastReportedZoom = scale
            self.lastReportedOrigin = origin
            self.onZoom?(scale, origin)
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
            // v3.40：基准缩放为 base（user=1 对应 zoomScale=base），仅 user>1.01 时让位给平移。
            if let canvas, canvas.zoomScale > self.base * 1.01 { return }
            let d = pan.translation(in: view)
            guard abs(d.x) > 70, abs(d.x) > abs(d.y) * 1.5 else { return }
            self.onPageSwipe?(d.x < 0 ? 1 : -1)
        }
    }
}
