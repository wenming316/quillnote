import UIKit
import PencilKit

/// 系统画笔模式专用画布：等画布真正加入 window 后再申请第一响应者，
/// 否则 makeUIView 阶段 becomeFirstResponder 会失败，系统工具条（PKToolPicker）不显示。
final class PickerAwareCanvas: PKCanvasView {
    var wantsFirstResponderOnWindow = false
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, wantsFirstResponderOnWindow {
            becomeFirstResponder()
        }
    }
}

/// 自绘视口渲染层（P3 新架构核心，作用于页面点坐标）。
///
/// 1. 数据层零烘焙：`canvas.drawing` 永远是页面点坐标（逻辑画布长边 1400），
///    落盘原样、打开原样，没有 toDevice / toLogical。
/// 2. 渲染层整体等比缩放：`contentView`（背景 + PKCanvasView）bounds 固定为页面逻辑尺寸，
///    整体施加 CGAffineTransform(scaleX: zoom, y: zoom)；坐标与线宽同乘一个矩阵，
///    「相对粗细 = 线宽 ÷ 图形尺寸」是缩放不变量，跨设备视觉一致。
/// 3. 不依赖 UIScrollView zoom：PKCanvasView 滚动/缩放全部禁用、zoomScale 恒 1；
///    双指捏合、双指平移、手形单指平移由视口层自定义手势驱动 transform / center。
/// 4. 撤销 / 重做接入已验证的 CanvasBridge（不可变字节历史、逐笔重建、三态回声判定）。
final class PageViewportView: UIView {

    // MARK: - 常量

    /// 最大放大倍率（相对整页 fit 的倍率）
    private static let maxZoomMultiple: CGFloat = 32
    /// 系统画笔工具条（全 App 单例）
    static let systemPicker: PKToolPicker = PKToolPicker()

    // MARK: - 基本属性

    let pageID: UUID
    let logicalSize: CGSize

    /// 页面承载视图：bounds = 页面逻辑尺寸，整体施加 transform
    let contentView: UIView = {
        let v = UIView()
        v.isOpaque = true
        v.backgroundColor = .white
        return v
    }()

    let backgroundView = PageBackgroundView(frame: .zero)

    /// 笔迹画布：frame == 页面逻辑尺寸、zoomScale 恒 1、滚动禁用
    let canvas = PickerAwareCanvas()

    /// 撤销/重做桥（由 EditorView 的 StateObject 持有）
    weak var bridge: CanvasBridge?

    // MARK: - 回调

    var onPersist: ((PKDrawing) -> Void)?
    var onInkChanged: ((UUID) -> Void)?
    /// 视口几何变化：页面点→屏幕的绝对缩放 scale 与页面左上角在视口坐标系的 origin。
    var onZoom: ((CGFloat, CGPoint) -> Void)?
    /// 相对整页 fit 的缩放档位（1...6），用于文档底图清晰度提升。
    var onZoomLevel: ((Int) -> Void)?
    var onPageSwipe: ((Int) -> Void)?

    // MARK: - 几何状态

    private(set) var zoom: CGFloat = 1
    private(set) var fitScale: CGFloat = 1
    private var contentCenter: CGPoint = .zero
    private var didInitialFit = false
    private var lastLayoutSize: CGSize = .zero
    private var lastReportedLevel = 0
    private var lastReportedScale: CGFloat = -1
    private var lastReportedOrigin: CGPoint = CGPoint(x: -99999, y: -99999)

    // MARK: - 交互状态

    private var systemModeActive = false
    private var handMode = false
    private var currentPen = PenConfig()

    // MARK: - 手势

    private var pinchRecognizer: UIPinchGestureRecognizer!
    private var panRecognizer: UIPanGestureRecognizer!
    private var handPanRecognizer: UIPanGestureRecognizer!
    private var panTotal: CGPoint = .zero

    // MARK: - 初始化

    init(pageID: UUID, logicalSize: CGSize) {
        self.pageID = pageID
        self.logicalSize = logicalSize
        super.init(frame: .zero)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        if systemModeActive {
            Self.systemPicker.setVisible(true, forFirstResponder: canvas)
            if canvas.window != nil { canvas.becomeFirstResponder() }
        }
        setNeedsLayout()
    }

    private func setup() {
        clipsToBounds = true
        backgroundColor = UIColor.secondarySystemBackground
        isMultipleTouchEnabled = true

        contentView.bounds = CGRect(origin: .zero, size: logicalSize)
        contentView.center = CGPoint(x: logicalSize.width / 2, y: logicalSize.height / 2)
        // 裁掉页面以外的任何溢出内容（背景/画布都必须严格等于页面逻辑尺寸）
        contentView.clipsToBounds = true
        addSubview(contentView)

        backgroundView.frame = contentView.bounds
        backgroundView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        contentView.addSubview(backgroundView)

        canvas.frame = contentView.bounds
        canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.clipsToBounds = true
        // 保留 UIScrollView 的正常滚动路径（系统 PKToolPicker / 内部手势都依赖它）：
        // contentSize == frame、min == max == 1，所以实际既不滚动也不缩放。
        canvas.isScrollEnabled = true
        canvas.bounces = false
        canvas.alwaysBounceVertical = false
        canvas.alwaysBounceHorizontal = false
        canvas.bouncesZoom = false
        canvas.minimumZoomScale = 1
        canvas.maximumZoomScale = 1
        canvas.zoomScale = 1
        canvas.contentSize = logicalSize
        canvas.showsVerticalScrollIndicator = false
        canvas.showsHorizontalScrollIndicator = false
        // 禁止 UIScrollView 自己的滚动/缩放：整页缩放由 contentView.transform 承担，
        // 若画布再滚动，笔迹层会与下层背景/底图错位。
        canvas.panGestureRecognizer.isEnabled = false
        canvas.pinchGestureRecognizer?.isEnabled = false
        canvas.delaysContentTouches = false
        canvas.canCancelContentTouches = false
        canvas.drawingPolicy = .anyInput
        canvas.delegate = self
        contentView.addSubview(canvas)

        pinchRecognizer = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinchRecognizer.delegate = self
        addGestureRecognizer(pinchRecognizer)

        panRecognizer = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        panRecognizer.minimumNumberOfTouches = 2
        panRecognizer.maximumNumberOfTouches = 2
        panRecognizer.delegate = self
        addGestureRecognizer(panRecognizer)

        handPanRecognizer = UIPanGestureRecognizer(target: self, action: #selector(handleHandPan(_:)))
        handPanRecognizer.minimumNumberOfTouches = 1
        handPanRecognizer.maximumNumberOfTouches = 1
        handPanRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        handPanRecognizer.delegate = self
        handPanRecognizer.isEnabled = false
        addGestureRecognizer(handPanRecognizer)
    }

    // MARK: - 对外接口

    /// 载入初始页面点笔迹（不触发 delegate 回调）。
    func setDrawing(_ drawing: PKDrawing) {
        let saved = canvas.delegate
        canvas.delegate = nil
        canvas.drawing = drawing
        canvas.delegate = saved
    }

    func configureBackground(template: String, gridSpacing: CGFloat, lineSpacing: CGFloat, image: UIImage?) {
        backgroundView.configure(template: template, gridSpacing: gridSpacing,
                                 lineSpacing: lineSpacing, image: image)
    }

    /// 应用笔配置 / 系统笔模式 / 套索模式。
    func applyInteraction(pen: PenConfig, systemToolMode: Bool, lassoActive: Bool) {
        canvas.isUserInteractionEnabled = !lassoActive

        if systemToolMode != systemModeActive {
            systemModeActive = systemToolMode
            if systemToolMode {
                Self.systemPicker.setVisible(true, forFirstResponder: canvas)
                Self.systemPicker.addObserver(canvas)
                canvas.wantsFirstResponderOnWindow = true
                if canvas.window != nil { canvas.becomeFirstResponder() }
                // 系统工具条尚未回写工具时，先给一个有效默认笔，避免 canvas.tool 为空导致无法落笔。
                if canvas.tool == nil {
                    canvas.tool = PKInkingTool(.pen, color: .label, width: 4)
                }
            } else {
                canvas.wantsFirstResponderOnWindow = false
                Self.systemPicker.removeObserver(canvas)
                Self.systemPicker.setVisible(false, forFirstResponder: canvas)
            }
        }

        currentPen = pen
        if systemToolMode {
            // 系统笔模式：全部系统画笔生效、单指可画（与经典笔手形互不影响）
            canvas.drawingPolicy = .anyInput
            handMode = false
        } else {
            canvas.tool = pen.makeTool()
            canvas.drawingPolicy = (pen.kind == .hand) ? .pencilOnly : .anyInput
            handMode = (pen.kind == .hand)
        }
        handPanRecognizer.isEnabled = handMode && !lassoActive
    }

    /// 回到整页 fit 视图（居中）。
    func fitToPage() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        fitScale = computeFit()
        zoom = fitScale
        contentCenter = CGPoint(x: bounds.midX, y: bounds.midY)
        didInitialFit = true
        lastLayoutSize = bounds.size
        lastReportedLevel = 0
        lastReportedScale = -1
        lastReportedOrigin = CGPoint(x: -99999, y: -99999)
        applyViewportTransform()
    }

    /// 视图销毁：保存最终笔迹（尊重固化切换标志）并断开桥的弱引用。
    func teardown() {
        if let bridge {
            if bridge.discardCurrentCanvasSaveOnDismantle {
                bridge.discardCurrentCanvasSaveOnDismantle = false
            } else {
                onPersist?(canvas.drawing)
            }
        } else {
            onPersist?(canvas.drawing)
        }
        if systemModeActive {
            // 与旧版 dismantle 一致：只移除观察者，不在销毁期强行改系统工具条可见性，
            // 避免换页时新旧画布交替导致工具条被误隐藏。
            canvas.wantsFirstResponderOnWindow = false
            Self.systemPicker.removeObserver(canvas)
            systemModeActive = false
        }
        bridge?.detachQuietly(canvas)
    }

    // MARK: - 视口几何

    override func layoutSubviews() {
        super.layoutSubviews()
        // 自愈：不信任任何历史状态，每次布局都把页面、背景、画布的几何对齐到
        // 「页面逻辑尺寸」。只要有一处 frame 偏离（换页/旋转/尺寸变化/异步回调），
        // 就会出现「只有一条区域能写、其余空白」的错位。这里统一纠正，杜绝该类问题。
        let pageBounds = CGRect(origin: .zero, size: logicalSize)
        if contentView.bounds.size != pageBounds.size || contentView.bounds.origin != .zero {
            contentView.bounds = pageBounds
        }
        if backgroundView.frame != pageBounds { backgroundView.frame = pageBounds }
        if canvas.frame != pageBounds { canvas.frame = pageBounds }
        if canvas.contentSize != pageBounds.size { canvas.contentSize = pageBounds.size }
        // PKCanvasView 是 UIScrollView：任何来源留下的 contentOffset 都会让笔迹层
        // 相对底图整体平移（表现为「只有一条区域能写、其余空白」）。非手势期间强制归零。
        if !canvas.isDragging, !canvas.isTracking, !canvas.isDecelerating,
           canvas.contentOffset != .zero {
            canvas.contentOffset = .zero
        }

        guard bounds.width > 1, bounds.height > 1 else { return }
        let sizeChanged = abs(bounds.width - lastLayoutSize.width) > 0.5 ||
                          abs(bounds.height - lastLayoutSize.height) > 0.5
        if !didInitialFit {
            lastLayoutSize = bounds.size
            fitToPage()
            return
        }
        guard sizeChanged else { return }
        let oldFit = fitScale
        let newFit = computeFit()
        let multiple = oldFit > 0 ? zoom / oldFit : 1
        fitScale = newFit
        lastLayoutSize = bounds.size
        if multiple <= 1.02 {
            zoom = newFit
        } else {
            zoom = clampedZoom(newFit * multiple)
        }
        contentCenter = CGPoint(x: bounds.midX, y: bounds.midY)
        applyViewportTransform()
    }

    private func computeFit() -> CGFloat {
        max(min(bounds.width / logicalSize.width, bounds.height / logicalSize.height), 0.01)
    }

    private func clampedZoom(_ z: CGFloat) -> CGFloat {
        min(max(z, fitScale), fitScale * Self.maxZoomMultiple)
    }

    private func clampedCenter(_ c: CGPoint) -> CGPoint {
        let vw = bounds.width
        let vh = bounds.height
        let w = logicalSize.width * zoom
        let h = logicalSize.height * zoom
        var x = c.x
        var y = c.y
        if w <= vw {
            x = vw / 2
        } else {
            x = min(max(x, vw - w / 2), w / 2)
        }
        if h <= vh {
            y = vh / 2
        } else {
            y = min(max(y, vh - h / 2), h / 2)
        }
        return CGPoint(x: x, y: y)
    }

    private func applyViewportTransform() {
        contentCenter = clampedCenter(contentCenter)
        contentView.transform = CGAffineTransform(scaleX: zoom, y: zoom)
        contentView.center = contentCenter
        // 纸型线宽按缩放补偿，保证屏幕上始终约 1pt 可见。
        backgroundView.renderScale = zoom

        guard fitScale > 0 else { return }
        let origin = CGPoint(x: contentCenter.x - logicalSize.width * zoom / 2,
                             y: contentCenter.y - logicalSize.height * zoom / 2)
        // 回调必须去重 + 异步：applyViewportTransform 在 layoutSubviews 中被调用，
        // 同步写 SwiftUI @State 会在布局周期内修改状态，轻则修改被丢弃（叠加层错位），
        // 重则触发 AttributeGraph 反复失效，整个画布界面锁死无法书写。
        let scaleChanged = abs(zoom - lastReportedScale) > 0.0005
        let originChanged = abs(origin.x - lastReportedOrigin.x) > 0.25 ||
                            abs(origin.y - lastReportedOrigin.y) > 0.25
        if scaleChanged || originChanged {
            lastReportedScale = zoom
            lastReportedOrigin = origin
            let reportScale = zoom
            let reportOrigin = origin
            DispatchQueue.main.async { [weak self] in
                self?.onZoom?(reportScale, reportOrigin)
            }
        }
        let level = Int(max(1.0, min(6.0, zoom / fitScale)))
        if level != lastReportedLevel {
            lastReportedLevel = level
            let reportLevel = level
            DispatchQueue.main.async { [weak self] in
                self?.onZoomLevel?(reportLevel)
            }
        }
    }

    // MARK: - 手势

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        guard bounds.width > 1 else { return }
        switch g.state {
        case .began:
            cancelInProgressCanvasDrawing()
        case .changed:
            let location = g.location(in: self)
            let oldZoom = zoom
            guard oldZoom > 0.0001 else { return }
            let target = clampedZoom(oldZoom * g.scale)
            g.scale = 1

            let half = CGPoint(x: logicalSize.width / 2, y: logicalSize.height / 2)
            let pagePoint = CGPoint(
                x: half.x + (location.x - contentCenter.x) / oldZoom,
                y: half.y + (location.y - contentCenter.y) / oldZoom
            )
            zoom = target
            contentCenter = CGPoint(
                x: location.x - (pagePoint.x - half.x) * target,
                y: location.y - (pagePoint.y - half.y) * target
            )
            applyViewportTransform()
        default:
            break
        }
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began:
            cancelInProgressCanvasDrawing()
            panTotal = .zero
        case .changed:
            let t = g.translation(in: self)
            g.setTranslation(.zero, in: self)
            panTotal.x += t.x
            panTotal.y += t.y
            if zoom > fitScale * 1.01 {
                contentCenter = CGPoint(x: contentCenter.x + t.x, y: contentCenter.y + t.y)
                applyViewportTransform()
            }
        case .ended, .cancelled:
            if zoom <= fitScale * 1.01,
               abs(panTotal.x) > 70,
               abs(panTotal.x) > abs(panTotal.y) * 1.5 {
                onPageSwipe?(panTotal.x < 0 ? 1 : -1)
            }
            panTotal = .zero
        default:
            break
        }
    }

    /// 手形浏览（经典笔模式）：单指平移（放大时）/ 翻页（整页时）。
    @objc private func handleHandPan(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began:
            panTotal = .zero
        case .changed:
            let t = g.translation(in: self)
            g.setTranslation(.zero, in: self)
            panTotal.x += t.x
            panTotal.y += t.y
            if zoom > fitScale * 1.01 {
                contentCenter = CGPoint(x: contentCenter.x + t.x, y: contentCenter.y + t.y)
                applyViewportTransform()
            }
        case .ended, .cancelled:
            if zoom <= fitScale * 1.01,
               abs(panTotal.x) > 70,
               abs(panTotal.x) > abs(panTotal.y) * 1.5 {
                onPageSwipe?(panTotal.x < 0 ? 1 : -1)
            }
            panTotal = .zero
        default:
            break
        }
    }

    /// 双指手势开始时，若手指书写已起笔，立即取消当前绘制手势，避免缩放时留下杂线。
    private func cancelInProgressCanvasDrawing() {
        let dg = canvas.drawingGestureRecognizer
        if dg.state == .began || dg.state == .changed {
            dg.isEnabled = false
            dg.isEnabled = true
        }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panRecognizer {
            return gestureRecognizer.numberOfTouches >= 2
        }
        if gestureRecognizer === handPanRecognizer {
            return handMode
        }
        return true
    }
}

// MARK: - PKCanvasViewDelegate

extension PageViewportView: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        let mine: [UIGestureRecognizer] = [pinchRecognizer, panRecognizer, handPanRecognizer]
        if mine.contains(where: { $0 === gestureRecognizer }) {
            return mine.contains(where: { $0 === otherGestureRecognizer }) ||
                   otherGestureRecognizer === canvas.drawingGestureRecognizer
        }
        return false
    }
}

extension PageViewportView: PKCanvasViewDelegate {
    /// 接管 PKCanvasView 的 UIScrollViewDelegate 后必须提供缩放视图，
    /// 否则 PencilKit 内部绘制层拿不到 zoom view，笔迹渲染与输入都会异常。
    /// 本架构 zoomScale 恒为 1（整页缩放由 contentView.transform 承担），返回内部绘制视图即与旧版一致。
    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        scrollView.subviews.first
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        onPersist?(canvasView.drawing)
        bridge?.handleDrawingChange()
        onInkChanged?(pageID)
    }
}
