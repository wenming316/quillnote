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

/// PencilKit 画布的 SwiftUI 包装（防丢失版）。
/// 关键：coordinator 自己持有 save 闭包（创建时快照，稳定），
/// 并在 dismantleUIView（退出/换页销毁）时强制落盘，杜绝笔迹丢失。
///
/// v2.43：保存/加载的尺寸一律用 GeometryReader 提供的 displaySize（可靠），
/// 绝不用 canvas.bounds.size（会被 PencilKit 的 zoom/contentSize 污染，前几版错位根因之一）。
struct InkCanvasView: UIViewRepresentable {
    let pageID: UUID
    let config: PenConfig
    let bridge: CanvasBridge
    /// 由 SwiftUI GeometryReader 提供的画布显示尺寸（point）。布局即有值，
    /// 用于跨设备笔迹坐标还原的目标尺寸，避免依赖 updateUIView 时 bounds 可能为零/被污染。
    let displaySize: CGSize
    /// 底图宽高比（w/h）；文档/图片页传实际比例，空白页传 nil。
    let backgroundAspect: CGFloat?
    /// 笔迹变化时回调（保存），由父视图传入；coordinator 持有稳定快照。
    /// displaySize 来自 GeometryReader；backgroundAspect 决定逻辑坐标归一化。
    let onSave: (PKDrawing, UUID, CGSize, CGFloat?) -> Void
    /// 加载当前页笔迹（磁盘原始，供兼容兜底）。
    let load: (UUID) -> PKDrawing
    /// 完整加载：把逻辑坐标笔迹还原到当前设备画布（含旧数据一次性迁移）。
    /// 每次都从磁盘原始逻辑坐标重新变换，可重复调用而不叠加。
    let loadFitted: (UUID, CGSize, CGFloat?) -> PKDrawing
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
        // 把可靠的尺寸快照交给 coordinator：此后所有 save 都用这一组值，
        // 与加载时的还原尺寸严格配对，保证 toLogical/toDevice 互逆。
        coord.displaySize = self.displaySize
        coord.backgroundAspect = self.backgroundAspect
        coord.loadFitted = self.loadFitted
        self.bridge.currentDisplaySize = self.displaySize

        // 从磁盘加载本页笔迹，还原到当前设备画布坐标系。
        // displaySize 在视图构建时已有效（GeometryReader）；若无效则退回磁盘原始值，
        // 由 updateUIView 在拿到有效尺寸后兜底还原。
        let initial: PKDrawing
        if self.displaySize.width > 4, self.displaySize.height > 4 {
            initial = self.loadFitted(self.pageID, self.displaySize, self.backgroundAspect)
            coord.didApplyDisplay = true
        } else {
            initial = self.load(self.pageID)
            coord.didApplyDisplay = false
        }
        canvas.drawing = initial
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
        canvas.minimumZoomScale = 1.0
        canvas.maximumZoomScale = self.zoomEnabled ? Self.maxZoomScale : 1.0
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
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        let coord = context.coordinator
        // 兜底还原：makeUIView 时 displaySize 无效（为零）时，布局完成后这里拿到有效尺寸，
        // 从磁盘原始逻辑坐标重新还原一次（loadFitted 幂等，不叠加）。
        if !coord.didApplyDisplay,
           self.displaySize.width > 4, self.displaySize.height > 4 {
            coord.displaySize = self.displaySize
            coord.backgroundAspect = self.backgroundAspect
            let device = self.loadFitted(self.pageID, self.displaySize, self.backgroundAspect)
            coord.didApplyDisplay = true
            if device.dataRepresentation() != canvas.drawing.dataRepresentation() {
                canvas.drawing = device
                // v3.30：程序化赋值后必须同步桥的基线与落盘，
                // 否则桥内基线仍停留在旧状态，后续用户落笔会把过期基线压入撤销栈，
                // 造成「撤销后旧笔迹成批复活」（与 v3.30 修复的根因同源）。
                // v3.31：attach 内部直接取画布回读值作为基线，无需外部传入 drawing。
                self.bridge.attach(canvas, pageID: self.pageID)
            }
        }
        // v3.18：画布可用尺寸/底图比例实质变化（缩略栏开关、旋转、分屏、窗口尺寸变化）时，
        // 必须把画布上的「设备坐标笔迹」按新尺寸重新还原。否则：
        //  1) 旧尺寸下映射的笔迹直接留在新画布上 → 相对底图错位、右侧被裁；
        //  2) 此时继续书写并用新尺寸保存，会把旧坐标笔迹归一化成错误的逻辑坐标，
        //     污染磁盘数据，使「有缩略栏 / 隐去缩略栏 / 导出 PDF」三者版面互不一致。
        // 正确做法：先用「旧尺寸」把画布上的最新笔迹落盘（逻辑坐标权威且尺寸无关），
        // 再用「新尺寸」从逻辑坐标重新还原到设备坐标，并重建该页撤销基线。
        let sizeChanged = coord.displaySize.width > 4 &&
            (abs(coord.displaySize.width - self.displaySize.width) > 1 ||
             abs(coord.displaySize.height - self.displaySize.height) > 1)
        let aspectChanged = coord.backgroundAspect.map { old in
            guard let new = self.backgroundAspect else { return true }
            return abs(old - new) > 0.0005
        } ?? (self.backgroundAspect != nil)
        if (sizeChanged || aspectChanged) && self.displaySize.width > 4, self.displaySize.height > 4 {
            // 关键：保存必须在更新快照之前，用旧尺寸归一化当前设备坐标笔迹。
            coord.save(canvas.drawing)
            coord.displaySize = self.displaySize
            coord.backgroundAspect = self.backgroundAspect
            let remapped = self.loadFitted(self.pageID, self.displaySize, self.backgroundAspect)
            coord.didApplyDisplay = true
            if remapped.dataRepresentation() != canvas.drawing.dataRepresentation() {
                canvas.drawing = remapped
                // 撤销历史里的快照都是旧设备坐标：尺寸变化后它们已失效，
                // 若撤销会把旧坐标笔迹写回新画布并再次污染逻辑坐标，故清空后重建基线。
                self.bridge.forgetPage(self.pageID)
                // v3.32：attach 内部直接取画布回读值作为基线（不可变字节），
                // 保证随后的 delegate 回声不会污染历史。
                self.bridge.attach(canvas, pageID: self.pageID)
            }
        }
        // 更新 coordinator 快照（尺寸/比例变化时用最新值保存，保证配对）。
        if coord.displaySize.width > 4 { coord.displaySize = self.displaySize }
        coord.backgroundAspect = self.backgroundAspect
        coord.loadFitted = self.loadFitted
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
        // 复位缩放：令牌变化时把画布缩放动画回 1x。
        if coord.lastResetToken != self.resetZoomToken {
            coord.lastResetToken = self.resetZoomToken
            canvas.setZoomScale(1.0, animated: true)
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
        /// 注入的磁盘保存：把「当前设备坐标笔迹 + 可靠尺寸 + 底图比例」交给 InkStore 归一化。
        let saveToStore: (PKDrawing, UUID, CGSize, CGFloat?) -> Void
        /// 与加载还原严格配对的尺寸/比例快照。
        var displaySize: CGSize = .zero
        var backgroundAspect: CGFloat? = nil
        var loadFitted: ((UUID, CGSize, CGFloat?) -> PKDrawing)?
        /// 是否已在有效尺寸下还原过笔迹，避免重复还原。
        var didApplyDisplay = false
        var lastConfig: PenConfig?
        var onPageSwipe: ((Int) -> Void)?
        var onInkChanged: ((UUID) -> Void)?
        var onZoom: ((CGFloat, CGPoint) -> Void)?
        var lastResetToken: Int = 0
        /// 手形浏览模式：单指滑动画布不绘制，可用于翻页/平移；书写模式要求双指翻页。
        var handMode: Bool = false

        init(pageID: UUID, bridge: CanvasBridge,
             saveToStore: @escaping (PKDrawing, UUID, CGSize, CGFloat?) -> Void) {
            self.pageID = pageID
            self.bridge = bridge
            self.saveToStore = saveToStore
        }

        /// 统一保存入口：所有路径（编辑期/程序化/销毁）都用可靠尺寸+比例归一化。
        func save(_ drawing: PKDrawing) {
            self.saveToStore(drawing, self.pageID, self.displaySize, self.backgroundAspect)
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
