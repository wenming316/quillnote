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
/// v3.28：
/// - 历史项支持两种：纯笔迹快照(.ink) 与固化双向转换(.flatten，含固化前/后两态)。
/// - 用「数据指纹幂等去重」+「延迟复位抑制标志」根治程序化赋值 drawing 触发
///   canvasViewDrawingDidChange 竞态导致的 redo 失效 / 撤销项重现问题。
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

    /// 每页独立的历史栈。lastDrawing 是当前画布上的笔迹基线（设备坐标）。
    private struct History {
        var undo: [HistoryItem] = []
        var redo: [HistoryItem] = []
        var lastDrawing = PKDrawing()
    }
    private var histories: [UUID: History] = [:]

    /// v3.28：程序化设置 drawing 的数据指纹队列（有界）。
    /// PencilKit 在程序化赋值 canvas.drawing 时也会触发 canvasViewDrawingDidChange，
    /// 且回调可能延迟到达。用指纹匹配识别这类"伪用户笔画"，不依赖任何布尔标志或 runloop 时序。
    private var programmaticFingerprints: [Data] = []
    private static let maxFingerprints = 12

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

    /// 套索拖拽中的预览（不记历史，但落盘）。
    func preview(_ drawing: PKDrawing) {
        guard let canvas = self.canvas else { return }
        self.applyProgrammatic(drawing, to: canvas)
        self.saveHook?(drawing)
    }

    /// 套索拖拽结束：把基线压入撤销栈，形成一步可撤销操作。
    func endGesture() {
        guard let base = self.gestureBase,
              let canvas = self.canvas,
              let id = self.currentPageID else { self.gestureBase = nil; return }
        var h = history(for: id)
        h.undo.append(.ink(base))
        if h.undo.count > 50 { h.undo.removeFirst() }
        h.redo.removeAll()
        h.lastDrawing = canvas.drawing
        histories[id] = h
        self.gestureBase = nil
        self.publishState(for: id)
    }

    /// 一次性外部改动（删除/剪切/粘贴/插入图案签名）：记历史 + 落盘。
    func commitExternal(_ drawing: PKDrawing) {
        guard let canvas = self.canvas, let id = self.currentPageID else { return }
        self.pushInkUndo(canvas.drawing, pageID: id)
        self.applyProgrammatic(drawing, to: canvas)
        self.saveHook?(drawing)
    }

    /// 固化：把固化转换（前/后两态）压入撤销栈，作为一步可撤销/重做的操作。
    /// before 为固化前完整快照；afterPage 为固化后的页元数据（底图已换成合成图）。
    func commitFlatten(before snapshot: PageContentSnapshot, afterPage: Page) {
        guard let id = self.currentPageID else { return }
        var h = history(for: id)
        h.undo.append(.flatten(before: snapshot, afterPage: afterPage))
        if h.undo.count > 50 { h.undo.removeFirst() }
        h.redo.removeAll()
        if let canvas = self.canvas { h.lastDrawing = canvas.drawing }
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
    /// 只重置"当前页"的 redo 栈；undo 历史保留，翻回来仍可撤销。
    func attach(_ canvas: PKCanvasView, pageID: UUID, initial drawing: PKDrawing) {
        self.canvas = canvas
        self.currentPageID = pageID
        var h = history(for: pageID)
        h.lastDrawing = drawing
        // 首次进入该页（无任何历史）时清空 redo；否则保留该页既有历史。
        if h.undo.isEmpty && h.redo.isEmpty {
            h.redo.removeAll()
        }
        histories[pageID] = h
        self.programmaticFingerprints.removeAll()
        self.publishState(for: pageID)
    }

    /// 用户笔画变化：由 Coordinator 的 delegate 调用，只负责历史记录（落盘由 Coordinator 直接完成）。
    /// v3.28：指纹去重 —— 程序化赋值 drawing 触发的回调按指纹识别并消费，不污染历史；
    /// 与当前基线相同的无实质变化也忽略。只有真实用户笔画才进入历史。
    func handleDrawingChange(_ current: PKDrawing) {
        guard let id = self.currentPageID else { return }
        let data = current.dataRepresentation()
        // 1) 程序化赋值的回调：指纹命中则消费一条并忽略。
        if let idx = self.programmaticFingerprints.firstIndex(of: data) {
            self.programmaticFingerprints.remove(at: idx)
            // 同步基线，防止后续真实笔画以旧基线入栈。
            var h = history(for: id)
            h.lastDrawing = current
            histories[id] = h
            return
        }
        // 2) 与当前基线相同（无实质变化）则忽略。
        if data == history(for: id).lastDrawing.dataRepresentation() { return }
        // 3) 真实用户笔画。
        self.pushInkUndo(current, pageID: id)
    }

    /// 把某 drawing 作为「上一步」压入 undo 栈并把当前基线推进一步。
    private func pushInkUndo(_ current: PKDrawing, pageID: UUID) {
        var h = history(for: pageID)
        h.undo.append(.ink(h.lastDrawing))
        if h.undo.count > 50 { h.undo.removeFirst() }
        h.redo.removeAll()
        h.lastDrawing = current
        histories[pageID] = h
        self.publishState(for: pageID)
    }

    func undo() {
        guard let canvas = self.canvas, let id = self.currentPageID else { return }
        var h = history(for: id)
        guard let item = h.undo.popLast() else { return }
        switch item {
        case .ink:
            // 笔迹：当前画布状态作为可重做的一步。
            h.redo.append(.ink(canvas.drawing))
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
        switch item {
        case .ink:
            h.undo.append(.ink(canvas.drawing))
        case .flatten:
            h.undo.append(item)
        }
        histories[id] = h
        self.apply(item, to: canvas, pageID: id, direction: .redo)
    }

    /// 清屏：清空前的笔迹可撤销。
    func clear() {
        guard let canvas = self.canvas, let id = self.currentPageID else { return }
        self.pushInkUndo(canvas.drawing, pageID: id)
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
            self.registerFingerprint(PKDrawing())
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
    private func restoreFlattenedState(afterPage: Page, pageID: UUID) {
        guard let restore = self.restorePageSnapshot else { return }
        let after = PageContentSnapshot(
            page: afterPage, inkData: nil, canvasData: nil, inkSchemaData: nil,
            texts: [], images: []
        )
        restore(after)
    }

    /// 程序化设置 drawing：登记指纹（供迟到的 delegate 回调识别）+ 同步基线。
    private func applyProgrammatic(_ drawing: PKDrawing, to canvas: PKCanvasView) {
        self.registerFingerprint(drawing)
        canvas.drawing = drawing
        if let id = self.currentPageID {
            var h = history(for: id)
            h.lastDrawing = drawing
            histories[id] = h
        }
    }

    /// 登记一条程序化 drawing 指纹（有界队列）。
    private func registerFingerprint(_ drawing: PKDrawing) {
        self.programmaticFingerprints.append(drawing.dataRepresentation())
        if self.programmaticFingerprints.count > Self.maxFingerprints {
            self.programmaticFingerprints.removeFirst()
        }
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
