import Foundation
import SwiftUI
import PencilKit

/// 连接 SwiftUI 工具栏与 PencilKit 画布的桥。
/// 自定义工具栏下 PencilKit 不会把笔画注册进 undoManager，因此自维护 PKDrawing 快照栈。
/// 撤销/重做栈按 pageID 隔离：换页不串页，翻回来仍能撤销本页历史。
final class CanvasBridge: ObservableObject {
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false

    /// 当前绑定的画布（弱引用）。
    private weak var canvas: PKCanvasView?
    private var currentPageID: UUID?

    /// 每页独立的历史栈。
    private struct History {
        var undo: [PKDrawing] = []
        var redo: [PKDrawing] = []
        var last = PKDrawing()
    }
    private var histories: [UUID: History] = [:]

    /// 程序化设置 drawing（undo/redo/clear）时抑制再次记入历史。
    private var suppressHistory = false

    /// 外部程序化改动后的落盘回调（由画布 coordinator 注入）。
    var saveHook: ((PKDrawing) -> Void)?

    /// 当前画布的实时笔迹（套索/插入读取用）。
    var liveDrawing: PKDrawing { self.canvas?.drawing ?? PKDrawing() }

    /// 当前画布的设备显示尺寸（point，来自 GeometryReader，不被 zoom 污染）。
    /// 供图案/签名插入等需要在「设备坐标系」里定位的程序化改动使用，
    /// 避免误用逻辑画布尺寸（InkStore.canvasSize 现为设备无关的逻辑尺寸）。
    var currentDisplaySize: CGSize = .zero

    /// 套索连续拖拽开始：记录基线 drawing。
    private var gestureBase: PKDrawing?
    func beginGesture() { self.gestureBase = self.canvas?.drawing }

    /// 套索拖拽中的预览（不记历史，但落盘）。
    func preview(_ drawing: PKDrawing) {
        guard let canvas = self.canvas else { return }
        self.suppressHistory = true
        canvas.drawing = drawing
        self.suppressHistory = false
        self.saveHook?(drawing)
    }

    /// 套索拖拽结束：把基线压入撤销栈，形成一步可撤销操作。
    func endGesture() {
        guard let base = self.gestureBase,
              let canvas = self.canvas,
              let id = self.currentPageID else { self.gestureBase = nil; return }
        var h = history(for: id)
        h.undo.append(base)
        if h.undo.count > 50 { h.undo.removeFirst() }
        h.redo.removeAll()
        h.last = canvas.drawing
        histories[id] = h
        self.gestureBase = nil
        self.publishState(for: id)
    }

    /// 一次性外部改动（删除/剪切/粘贴/插入图案签名）：记历史 + 落盘。
    func commitExternal(_ drawing: PKDrawing) {
        guard let canvas = self.canvas, let id = self.currentPageID else { return }
        var h = history(for: id)
        h.undo.append(canvas.drawing)
        if h.undo.count > 50 { h.undo.removeFirst() }
        h.redo.removeAll()
        histories[id] = h
        self.suppressHistory = true
        canvas.drawing = drawing
        var h2 = history(for: id)
        h2.last = drawing
        histories[id] = h2
        self.suppressHistory = false
        self.saveHook?(drawing)
        self.publishState(for: id)
    }

    private func history(for id: UUID) -> History {
        if let h = histories[id] { return h }
        let h = History()
        histories[id] = h
        return h
    }

    /// 画布出现时绑定并建立该页基线（加载的笔迹作为起点，不进入撤销栈）。
    /// 只重置“当前页”的 redo 栈；undo 历史保留，翻回来仍可撤销。
    func attach(_ canvas: PKCanvasView, pageID: UUID, initial drawing: PKDrawing) {
        self.canvas = canvas
        self.currentPageID = pageID
        var h = history(for: pageID)
        h.last = drawing
        // 首次进入该页（无任何历史）时清空 redo；否则保留该页既有历史。
        if h.undo.isEmpty && h.redo.isEmpty {
            h.redo.removeAll()
        }
        histories[pageID] = h
        self.suppressHistory = false
        self.publishState(for: pageID)
    }

    /// 用户笔画变化：变化前的 drawing 压入该页撤销栈。
    func recordChange(_ current: PKDrawing) {
        guard !self.suppressHistory, let id = self.currentPageID else { return }
        var h = history(for: id)
        h.undo.append(h.last)
        if h.undo.count > 50 { h.undo.removeFirst() }
        h.redo.removeAll()
        h.last = current
        histories[id] = h
        self.publishState(for: id)
    }

    func undo() {
        guard let canvas = self.canvas, let id = self.currentPageID else { return }
        var h = history(for: id)
        guard let prev = h.undo.popLast() else { return }
        h.redo.append(canvas.drawing)
        histories[id] = h
        self.apply(prev, to: canvas, pageID: id)
    }

    func redo() {
        guard let canvas = self.canvas, let id = self.currentPageID else { return }
        var h = history(for: id)
        guard let next = h.redo.popLast() else { return }
        h.undo.append(canvas.drawing)
        histories[id] = h
        self.apply(next, to: canvas, pageID: id)
    }

    /// 清屏：清空前的笔迹可撤销。
    func clear() {
        guard let canvas = self.canvas, let id = self.currentPageID else { return }
        var h = history(for: id)
        h.undo.append(canvas.drawing)
        if h.undo.count > 50 { h.undo.removeFirst() }
        h.redo.removeAll()
        histories[id] = h
        self.apply(PKDrawing(), to: canvas, pageID: id)
    }

    private func apply(_ drawing: PKDrawing, to canvas: PKCanvasView, pageID: UUID) {
        self.suppressHistory = true
        canvas.drawing = drawing
        var h = history(for: pageID)
        h.last = drawing
        histories[pageID] = h
        self.suppressHistory = false
        self.publishState(for: pageID)
    }

    /// 视图销毁时调用：只断开“当前正绑定”的那块画布。
    /// 关键：换页时 SwiftUI 可能先 attach 新画布再 dismantle 旧画布，
    /// 必须做身份校验，否则旧画布销毁会把新画布的引用清掉，导致撤销/重做/清空全部失效。
    /// 绝不修改 @Published —— 在 dismantleUIView（销毁过程中）发布会触发 AttributeGraph 崩溃。
    func detachQuietly(_ canvas: PKCanvasView) {
        guard self.canvas === canvas else { return }
        self.canvas = nil
        self.currentPageID = nil
    }

    /// 某页被删除或固化时丢弃其历史，避免撤销残留把旧笔迹重新写回。
    /// 若丢的是当前页，同步发布一次状态把 canUndo/canRedo 复位。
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
