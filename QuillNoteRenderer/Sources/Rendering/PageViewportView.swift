import UIKit
import PencilKit

/// 自绘视口渲染层（P3 新架构核心）。
///
/// 与旧方案的根本区别：
/// 1. **数据层零烘焙**：`canvas.drawing` 永远是页面点坐标（逻辑画布长边 1400），
///    落盘原样写、打开原样读。没有任何 toDevice / toLogical 改写，天然幂等。
/// 2. **渲染层整体等比缩放**：`contentView`（纸张 + PKCanvasView）是固定逻辑尺寸的页面，
///    整个页面视图通过一个 CGAffineTransform 等比缩放到屏幕；坐标与线宽（PKStrokePoint.size）
///    被同一个矩阵同时缩放 → 「相对粗细 = 线宽 ÷ 图形尺寸」是缩放不变量，跨设备视觉一致。
/// 3. **不依赖 UIScrollView zoom**：PKCanvasView 的 scroll/zoom 全部禁用、zoomScale 恒为 1；
///    双指捏合与平移由加在视口上的自定义手势驱动 `contentView.transform` / `center`，
///    因此不存在 zoomScale<1 时可用区缩成纸张矩形、四周死区的问题。
final class PageViewportView: UIView {

    // MARK: - 常量

    /// 最大放大倍率（相对整页 fit 的倍率）
    private static let maxZoomMultiple: CGFloat = 24
    private static let maxUndoEntries = 200

    // MARK: - 视图

    /// 页面承载视图：bounds = 逻辑画布尺寸，整体施加 transform
    private let contentView: UIView = {
        let v = UIView()
        v.isOpaque = true
        v.backgroundColor = .white
        return v
    }()

    private let paperView = PaperBackdropView(frame: .zero)

    /// 笔迹画布：frame == 页面逻辑尺寸、zoomScale 恒 1、滚动禁用
    let canvas = PKCanvasView()

    // MARK: - 几何状态

    let logicalSize: CGSize

    /// 绝对缩放：1 页面点 → zoom 屏幕点
    private(set) var zoom: CGFloat = 1
    /// 整页 fit 的缩放基准
    private(set) var fitScale: CGFloat = 1
    /// 内容视图中心（self 坐标系）
    private var contentCenter: CGPoint = .zero
    private var didInitialFit = false
    private var lastLayoutSize: CGSize = .zero

    // MARK: - 回调

    var onDrawingChanged: ((PKDrawing) -> Void)?
    var onHistoryChanged: ((Bool, Bool) -> Void)?
    /// 相对整页 fit 的缩放百分比（100 = 整页刚好完整可见）
    var onZoomChanged: ((Int) -> Void)?

    // MARK: - 撤销/重做（页面点坐标字节快照）

    private var undoStack: [Data] = []
    private var redoStack: [Data] = []
    /// 最近一次「稳定」状态（笔画结束 / 程序化改动）。
    private var committedData: Data = PKDrawing().dataRepresentation()
    private var commitWork: DispatchWorkItem?
    private var programmaticTarget: Data?
    private var programmaticPrevious: Data?

    // MARK: - 手势

    private var pinchRecognizer: UIPinchGestureRecognizer!
    private var panRecognizer: UIPanGestureRecognizer!

    // MARK: - 初始化

    init(logicalSize: CGSize) {
        self.logicalSize = logicalSize
        super.init(frame: .zero)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        commitWork?.cancel()
    }

    private func setup() {
        clipsToBounds = true
        backgroundColor = UIColor.secondarySystemBackground
        isMultipleTouchEnabled = true

        contentView.bounds = CGRect(origin: .zero, size: logicalSize)
        contentView.center = CGPoint(x: logicalSize.width / 2, y: logicalSize.height / 2)
        addSubview(contentView)

        paperView.frame = contentView.bounds
        paperView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        paperView.style = .ruled
        contentView.addSubview(paperView)

        canvas.frame = contentView.bounds
        canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.clipsToBounds = true
        canvas.isScrollEnabled = false
        canvas.alwaysBounceVertical = false
        canvas.alwaysBounceHorizontal = false
        canvas.bouncesZoom = false
        canvas.minimumZoomScale = 1
        canvas.maximumZoomScale = 1
        canvas.zoomScale = 1
        canvas.contentSize = logicalSize
        canvas.showsVerticalScrollIndicator = false
        canvas.showsHorizontalScrollIndicator = false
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
    }

    // MARK: - 对外接口

    /// 设置纸张样式。
    var paperStyle: PaperKind = .ruled {
        didSet { paperView.style = paperStyle }
    }

    /// 载入一页笔迹（页面点坐标，原样使用）。
    func load(drawing: PKDrawing) {
        commitWork?.cancel()
        commitWork = nil
        undoStack.removeAll()
        redoStack.removeAll()
        programmaticTarget = nil
        programmaticPrevious = nil
        canvas.drawing = drawing
        committedData = canvas.drawing.dataRepresentation()
        publishHistory()
    }

    /// 应用画笔配置。
    func apply(pen: RendererPen) {
        canvas.drawingPolicy = (pen.kind == .hand) ? .pencilOnly : .anyInput
        canvas.tool = pen.makeTool()
    }

    /// 立即提交尚未落历史的改动（切页/退出前调用）。
    func flushPending() {
        commitPending()
    }

    func clear() {
        commitPending()
        let current = canvas.drawing.dataRepresentation()
        let empty = PKDrawing()
        if current != empty.dataRepresentation() {
            pushUndo(current)
            redoStack.removeAll()
        }
        applyProgrammatic(empty)
        publishHistory()
        onDrawingChanged?(canvas.drawing)
    }

    func undo() {
        commitPending()
        guard let item = undoStack.popLast() else {
            publishHistory()
            return
        }
        redoStack.append(canvas.drawing.dataRepresentation())
        if let drawing = try? PKDrawing(data: item) {
            applyProgrammatic(drawing)
            onDrawingChanged?(canvas.drawing)
        }
        publishHistory()
    }

    func redo() {
        commitPending()
        guard let item = redoStack.popLast() else {
            publishHistory()
            return
        }
        undoStack.append(canvas.drawing.dataRepresentation())
        if let drawing = try? PKDrawing(data: item) {
            applyProgrammatic(drawing)
            onDrawingChanged?(canvas.drawing)
        }
        publishHistory()
    }

    /// 回到整页 fit 视图（居中）。
    func fitToPage() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        fitScale = computeFit()
        zoom = fitScale
        contentCenter = CGPoint(x: bounds.midX, y: bounds.midY)
        didInitialFit = true
        applyViewportTransform()
    }

    // MARK: - 视口几何

    override func layoutSubviews() {
        super.layoutSubviews()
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
        let userMultiple = oldFit > 0 ? zoom / oldFit : 1
        fitScale = newFit
        lastLayoutSize = bounds.size
        if userMultiple <= 1.02 {
            zoom = newFit
            contentCenter = CGPoint(x: bounds.midX, y: bounds.midY)
        } else {
            zoom = clampedZoom(newFit * userMultiple)
            contentCenter = CGPoint(x: bounds.midX, y: bounds.midY)
        }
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
        if fitScale > 0 {
            let pct = Int((zoom / fitScale * 100).rounded())
            onZoomChanged?(pct)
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
            // 捏合中心下的页面点，缩放后保持不动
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
        case .changed:
            let t = g.translation(in: self)
            g.setTranslation(.zero, in: self)
            guard t != .zero else { return }
            contentCenter = CGPoint(x: contentCenter.x + t.x, y: contentCenter.y + t.y)
            applyViewportTransform()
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

    /// 单指平移手势（双指才生效）。UIView 已声明该方法，需 override 覆盖。
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panRecognizer {
            return gestureRecognizer.numberOfTouches >= 2
        }
        return true
    }

    // MARK: - 撤销/重做内部

    private func pushUndo(_ data: Data) {
        undoStack.append(data)
        if undoStack.count > Self.maxUndoEntries {
            undoStack.removeFirst(undoStack.count - Self.maxUndoEntries)
        }
    }

    private func scheduleCommit() {
        commitWork?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.commitPending()
        }
        commitWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    private func commitPending() {
        commitWork?.cancel()
        commitWork = nil
        let current = canvas.drawing.dataRepresentation()
        guard current != committedData else { return }
        pushUndo(committedData)
        redoStack.removeAll()
        committedData = current
        publishHistory()
    }

    private func applyProgrammatic(_ drawing: PKDrawing) {
        programmaticTarget = drawing.dataRepresentation()
        programmaticPrevious = canvas.drawing.dataRepresentation()
        canvas.drawing = drawing
        committedData = canvas.drawing.dataRepresentation()
    }

    private func publishHistory() {
        onHistoryChanged?(!undoStack.isEmpty, !redoStack.isEmpty)
    }

    private static func isEquivalent(_ drawing: PKDrawing, data: Data) -> Bool {
        if drawing.dataRepresentation() == data { return true }
        guard let other = try? PKDrawing(data: data) else { return false }
        if other.strokes.count != drawing.strokes.count { return false }
        for i in 0..<drawing.strokes.count {
            let a = drawing.strokes[i]
            let b = other.strokes[i]
            let ba = a.renderBounds
            let bb = b.renderBounds
            if abs(ba.origin.x - bb.origin.x) > 2 { return false }
            if abs(ba.origin.y - bb.origin.y) > 2 { return false }
            if abs(ba.width - bb.width) > 2 { return false }
            if abs(ba.height - bb.height) > 2 { return false }
        }
        return true
    }
}

// MARK: - PKCanvasViewDelegate

extension PageViewportView: PKCanvasViewDelegate {
    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        let live = canvasView.drawing
        let liveData = live.dataRepresentation()

        // 程序化赋值的回声：不入历史
        if let target = programmaticTarget {
            if Self.isEquivalent(live, data: target) {
                programmaticTarget = nil
                programmaticPrevious = nil
                committedData = liveData
                onDrawingChanged?(live)
                return
            }
            if let previous = programmaticPrevious,
               Self.isEquivalent(live, data: previous) {
                return // 画布尚未完成替换
            }
        }

        if liveData == committedData { return }

        // 用户书写 / 擦除：延迟合并为一步历史（笔画结束 0.35s 后提交）
        scheduleCommit()
        onDrawingChanged?(live)
    }
}

// MARK: - 手势代理

extension PageViewportView: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // 自身两个手势互不阻塞；与 PencilKit 的绘制手势并存，保证双指捏合随时可用
        // （双指手势真正开始时会主动取消进行中的绘制手势）。
        if gestureRecognizer === pinchRecognizer || gestureRecognizer === panRecognizer {
            return otherGestureRecognizer === pinchRecognizer ||
                   otherGestureRecognizer === panRecognizer ||
                   otherGestureRecognizer === canvas.drawingGestureRecognizer
        }
        return false
    }
}
