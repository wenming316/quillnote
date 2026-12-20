import Foundation
import SwiftUI
import PencilKit

/// 一页的完整内容快照：用于「固化」这类跨 store 操作的撤销/重做。
/// 与 PageSnapshot（跨页剪贴板）结构一致，但只作用于当前单页的恢复。
struct PageContentSnapshot {
    var page: Page
    var inkData: Data?
    var canvasData: Data?
    var inkSchemaData: Data?
    var texts: [TextAnnotation]
    var images: [(annotation: ImageAnnotation, data: Data?)]
}

/// 连接 SwiftUI 工具栏与 PencilKit 画布的桥。
/// 自定义工具栏下 PencilKit 不会把笔画注册进 undoManager，因此自维护 PKDrawing 快照栈。
/// 撤销/重做栈按 pageID 隔离：换页不串页，翻回来仍能撤销本页历史。
///
/// v3.30（第三次重写撤销核心，根治「撤销后旧笔迹成批复活」）：
///
/// 根因（经 24.9s 录屏逐帧像素级分析定位）：
///   PencilKit 在 `canvas.drawing = X`（程序化赋值）时**并不保证**回调
///   `canvasViewDrawingDidChange`。于是撤销把画布清空后，桥内的「当前状态基线」
///   `last` 仍停留在撤销前的旧状态（内含全部旧笔迹）。
///   随后用户落笔时，`handleDrawingChange` 会把这个**过期基线当作「变化前的状态」
///   压入撤销栈**，并把「旧笔迹 + 新笔」当作新基线。
///   再撤销一次 → 旧笔迹被完整写回画布 → 表现为「撤销到空后画一笔，
///   之前撤销的笔迹成批复活」。重做同样会写回错误的旧状态。
///
/// 修复（不依赖 PencilKit 是否回调、也不依赖任何字节指纹）：
///   1) 撤销栈的快照一律取**画布实时状态** `canvas.drawing`，不再取可能过期的 `last`；
///   2) 程序化改动后**同步**把基线更新为目标值，并**主动落盘**，
///      使「基线 == 画布真实状态」恒成立；
///   3) 真实用户笔画由「当前画布内容 vs 基线」判定：内容变化才入栈，
///      程序化回调（若到达）因内容相同而被幂等忽略；
///   4) 历史项支持两种：纯笔迹快照(.ink) 与固化双向转换(.flatten)。
final class CanvasBridge: ObservableObject {
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false

    /// 当前绑定的画布（弱引用）。
    private weak var canvas: PKCanvasView?
    private var currentPageID: UUID?

    /// 单条历史动作：笔迹快照，或固化转换（含固化前/后两个状态，双向可撤销重做）。
    enum HistoryItem {
        case ink(PKDrawing)
        case flatten(before: PageContentSnapshot, afterPage: Page)
    }

    /// 每页独立的历史栈。last 是该页「当前画布应有的 drawing」基线（设备坐标）。
    private struct History {
        var undo: [HistoryItem] = []
        var redo: [HistoryItem] = []
        var last = PKDrawing()
    }
    private var histories: [UUID: History] = [:]

    /// 外部程序化改动后的落盘回调（由画布 coordinator 注入）。
    var saveHook: ((PKDrawing) -> Void)?
    /// 整页内容快照的恢复回调（由 EditorView 注入）：撤销/重做固化时调用。
    /// 参数为目标快照；闭包内部负责恢复 page 元数据 + ink/text/image 三层 + 底图文件。
    var restorePageSnapshot: ((PageContentSnapshot) -> Void)?
    /// 固化状态切换中：旧画布即将因 sourceFile 变化被销毁，其 drawing（旧态）不得在
    /// dismantle 时落盘覆盖刚恢复的笔迹。dismantleUIView 检查此标志并消费后跳过保存。
    var discardCurrentCanvasSaveOnDismantle = false
    /// 请求丢弃当前画布的销毁保存（固化/撤销固化切换底图前调用）。
    func invalidateCurrentCanvasSave() { self.discardCurrentCanvasSaveOnDismantle = true }

    /// 当前画布的实时笔迹（套索/插入读取用）。
    var liveDrawing: PKDrawing { self.canvas?.drawing ?? PKDrawing() }

    /// 当前画布的设备显示尺寸（point，来自 GeometryReader，不被 zoom 污染）。
    /// 供图案/签名插入等需要在「设备坐标系」里定位的程序化改动使用，
    /// 避免误用逻辑画布尺寸（InkStore.canvasSize 现为设备无关的逻辑尺寸）。
    var currentDisplaySize: CGSize = .zero

    // MARK: - 套索手势（连续预览，结束时形成一步可撤销操作）

    /// 套索连续拖拽开始：记录基线 drawing。
    private var gestureBase: PKDrawing?
    func beginGesture() { self.gestureBase = self.canvas?.drawing }

    /// 套索拖拽中的预览（不记历史，只同步基线 + 落盘）。
    func preview(_ drawing: PKDrawing) {
        guard let canvas = self.canvas else { return }
        self.applyProgrammatic(drawing, to: canvas)
    }

    /// 套索拖拽结束：把基线压入撤销栈，形成一步可撤销操作。
    func endGesture() {
        guard let base = self.gestureBase,
              let canvas = self.canvas,
              let id = self.currentPageID else { self.gestureBase = nil; return }
        // 只有确实发生了几何变化才形成一步历史，避免空操作污染撤销栈。
        if base.dataRepresentation() != canvas.drawing.dataRepresentation() {
            self.forcePushUndo(base, pageID: id)
            self.setLast(canvas.drawing, pageID: id)
        }
        self.gestureBase = nil
    }

    /// 一次性外部改动（删除/剪切/粘贴/插入图案签名）：记历史 + 落盘。
    func commitExternal(_ drawing: PKDrawing) {
        guard let canvas = self.canvas, let id = self.currentPageID else { return }
        self.forcePushUndo(canvas.drawing, pageID: id)
        self.applyProgrammatic(drawing, to: canvas)
    }

    /// 固化：把固化转换（前/后两态）压入撤销栈，作为一步可撤销/重做的操作。
    /// before 为固化前完整快照；afterPage 为固化后的页元数据（底图已换成合成图）。
    func commitFlatten(before snapshot: PageContentSnapshot, afterPage: Page) {
        guard let id = self.currentPageID else { return }
        var h = history(for: id)
        h.undo.append(.flatten(before: snapshot, afterPage: afterPage))
        if h.undo.count > 50 { h.undo.removeFirst() }
        h.redo.removeAll()
        histories[id] = h
        self.publishState(for: id)
    }

    private func history(for id: UUID) -> History {
        if let h = histories[id] { return h }
        let h = History()
        histories[id] = h
        return h
    }

    /// 画布出现时绑定并建立该页基线（加载的笔迹作为起点，不进入撤销栈）。
    /// 翻回来仍保留该页既有 undo 历史。
    func attach(_ canvas: PKCanvasView, pageID: UUID, initial drawing: PKDrawing) {
        self.canvas = canvas
        self.currentPageID = pageID
        var h = history(for: pageID)
        h.last = drawing
        histories[pageID] = h
        self.publishState(for: pageID)
    }

    /// 画布 drawing 变化的统一入口（用户笔画，或程序化赋值的回调）。
    ///
    /// 判定「是否为真实用户笔画」的标准：把**画布实时内容**与**基线**比较。
    /// - 程序化改动（撤销/重做/清空/外部改动/套索）都会在赋值画布的**同一时刻**
    ///   同步更新基线，因此它们随后的回调（若 PencilKit 触发）读到相同内容 → 幂等忽略；
    /// - 真实用户笔画必然使画布内容变化 → 入栈，并清空 redo。
    ///
    /// 关键：入栈的快照取**画布实时状态**（而非可能过期的基线），
    /// 这是「撤销后旧笔迹成批复活」的根治点。
    func handleDrawingChange(_ current: PKDrawing) {
        guard let id = self.currentPageID, let canvas = self.canvas else { return }
        // 以画布实时内容为准：PencilKit 回调时 canvas.drawing 已是最新真实状态。
        let live = canvas.drawing
        var h = history(for: id)
        if live.dataRepresentation() == h.last.dataRepresentation() { return }
        // 真实用户笔画：把「变化前的真实画布状态」压入 undo，当前成为新基线。
        h.undo.append(.ink(h.last))
        if h.undo.count > 50 { h.undo.removeFirst() }
        h.redo.removeAll()
        h.last = live
        histories[id] = h
        self.publishState(for: id)
    }

    /// 无条件把某 drawing 作为「上一步」压入该页撤销栈（主动操作使用）。
    private func forcePushUndo(_ drawing: PKDrawing, pageID: UUID) {
        var h = history(for: pageID)
        h.undo.append(.ink(drawing))
        if h.undo.count > 50 { h.undo.removeFirst() }
        h.redo.removeAll()
        histories[pageID] = h
        self.publishState(for: id)
    }

    /// 只同步某页基线（不记历史）。
    private func setLast(_ drawing: PKDrawing, pageID: UUID) {
        var h = history(for: pageID)
        h.last = drawing
        histories[pageID] = h
    }

    func undo() {
        guard let canvas = self.canvas, let id = self.currentPageID else { return }
        var h = history(for: id)
        guard let item = h.undo.popLast() else { return }
        // 当前状态取**画布实时内容**：基线可能因 PencilKit 未回调而滞后，
        // 用滞后的基线压 redo 会让重做写回错误的旧状态。
        let current = canvas.drawing
        switch item {
        case .ink:
            h.redo.append(.ink(current))
        case .flatten:
            // 固化是可逆的双向项，原样压入 redo（redo 时施加 after 态）。
            h.redo.append(item)
        }
        histories[id] = h
        self.apply(item, to: canvas, pageID: id, direction: .undo)
    }

    func redo() {
        guard let canvas = self.canvas, let id = self.currentPageID else { return }
        var h = history(for: id)
        guard let item = h.redo.popLast() else { return }
        let current = canvas.drawing
        switch item {
        case .ink:
            h.undo.append(.ink(current))
        case .flatten:
            h.undo.append(item)
        }
        histories[id] = h
        self.apply(item, to: canvas, pageID: id, direction: .redo)
    }

    /// 清屏：清空前的笔迹可撤销。
    func clear() {
        guard let canvas = self.canvas, let id = self.currentPageID else { return }
        self.forcePushUndo(canvas.drawing, pageID: id)
        self.applyProgrammatic(PKDrawing(), to: canvas)
    }

    private enum ApplyDirection { case undo, redo }

    /// 应用一条历史动作：笔迹快照直接设 drawing；固化按其双向状态恢复对应一态。
    private func apply(_ item: HistoryItem, to canvas: PKCanvasView,
                       pageID: UUID, direction: ApplyDirection) {
        switch item {
        case .ink(let drawing):
            self.applyProgrammatic(drawing, to: canvas)
        case .flatten(let before, let afterPage):
            // 固化撤销 → 恢复固化前快照；重做 → 施加固化后状态（新底图 + 清空标注层）。
            // 切底图会触发画布重建；旧画布销毁时不得用其旧 drawing 覆盖刚恢复的数据。
            self.invalidateCurrentCanvasSave()
            if direction == .undo {
                self.restorePageSnapshot?(before)
            } else {
                self.restoreFlattenedState(afterPage: afterPage, pageID: pageID)
            }
            self.saveHook?(PKDrawing())
        }
        self.publishState(for: pageID)
    }

    /// 重做固化：把页面切回固化后状态（底图=合成图、三层标注清空）。
    /// 画布因 sourceFile 变化重建，attach 会用恢复后的空笔迹重设基线，无需在此手动设置。
    private func restoreFlattenedState(afterPage: Page, pageID: UUID) {
        guard let restore = self.restorePageSnapshot else { return }
        let after = PageContentSnapshot(
            page: afterPage, inkData: nil, canvasData: nil, inkSchemaData: nil,
            texts: [], images: []
        )
        restore(after)
    }

    /// 程序化设置 drawing：**同步**更新基线 → 赋值画布 → 主动落盘。
    ///
    /// 三步缺一不可：
    /// 1) 先同步基线，保证「基线 == 画布真实状态」恒成立，
    ///    这样随后的 delegate 回调（无论是否到达）都不会把程序化改动当成用户笔画；
    /// 2) 赋值画布；
    /// 3) 主动落盘（不依赖 delegate 是否回调），否则撤销后的状态可能只存在于内存、
    ///    换页/退出时又被旧数据覆盖。
    private func applyProgrammatic(_ drawing: PKDrawing, to canvas: PKCanvasView) {
        if let id = self.currentPageID { self.setLast(drawing, pageID: id) }
        canvas.drawing = drawing
        self.saveHook?(drawing)
    }

    /// 视图销毁时调用：只断开"当前正绑定"的那块画布。
    /// 关键：换页时 SwiftUI 可能先 attach 新画布再 dismantle 旧画布，
    /// 必须做身份校验，否则旧画布销毁会把新画布的引用清掉，导致撤销/重做/清空全部失效。
    /// 绝不修改 @Published —— 在 dismantleUIView（销毁过程中）发布会触发 AttributeGraph 崩溃。
    func detachQuietly(_ canvas: PKCanvasView) {
        guard self.canvas === canvas else { return }
        self.canvas = nil
        self.currentPageID = nil
    }

    /// 某页被删除或尺寸变化时丢弃其历史，避免撤销残留把旧笔迹重新写回。
    func forgetPage(_ pageID: UUID) {
        histories.removeValue(forKey: pageID)
        if self.currentPageID == pageID { self.publishState(for: pageID) }
    }

    /// 幂等发布：避免无变化也触发 SwiftUI 刷新。
    private func publishState(for id: UUID) {
        let h = history(for: id)
        let undo = !h.undo.isEmpty
        let redo = !h.redo.isEmpty
        if self.canUndo != undo || self.canRedo != redo {
            self.canUndo = undo
            self.canRedo = redo
        }
    }
}
