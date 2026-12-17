import Foundation
import SwiftUI
import PencilKit

/// 连接 SwiftUI 工具栏与 PencilKit 画布的桥。
/// 撤销/重做用自维护的 PKDrawing 快照栈 —— 自定义工具栏下 PencilKit 不会把笔画
/// 注册进 undoManager，所以不能依赖原生 undoManager（那会导致撤销永远无效）。
final class CanvasBridge: ObservableObject {
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false

    weak var canvas: PKCanvasView?

    private var undoStack: [PKDrawing] = []
    private var redoStack: [PKDrawing] = []
    private var lastDrawing = PKDrawing()
    /// 程序化设置 drawing（undo/redo/clear）时抑制再次记入历史。
    private var suppressHistory = false

    /// 画布创建后建立基线，清空历史。
    func attach(_ canvas: PKCanvasView, initial drawing: PKDrawing) {
        self.canvas = canvas
        self.undoStack.removeAll()
        self.redoStack.removeAll()
        self.lastDrawing = drawing
        self.suppressHistory = false
        self.publishState()
    }

    /// 每次用户笔画变化后调用：把变化前的 drawing 压入撤销栈。
    func recordChange(_ current: PKDrawing) {
        guard !self.suppressHistory else { return }
        self.undoStack.append(self.lastDrawing)
        if self.undoStack.count > 50 { self.undoStack.removeFirst() }
        self.redoStack.removeAll()
        self.lastDrawing = current
        self.publishState()
    }

    func undo() {
        guard let canvas = self.canvas, let prev = self.undoStack.popLast() else { return }
        self.redoStack.append(canvas.drawing)
        self.apply(prev, to: canvas)
    }

    func redo() {
        guard let canvas = self.canvas, let next = self.redoStack.popLast() else { return }
        self.undoStack.append(canvas.drawing)
        self.apply(next, to: canvas)
    }

    /// 清屏：清空前的笔迹可撤销。
    func clear() {
        guard let canvas = self.canvas else { return }
        self.undoStack.append(canvas.drawing)
        self.redoStack.removeAll()
        self.apply(PKDrawing(), to: canvas)
    }

    private func apply(_ drawing: PKDrawing, to canvas: PKCanvasView) {
        self.suppressHistory = true
        canvas.drawing = drawing
        self.lastDrawing = drawing
        self.suppressHistory = false
        self.publishState()
    }

    /// 视图销毁时调用：只断引用，绝不修改 @Published。
    /// 在 dismantleUIView（销毁过程中）发布状态变化会触发 SwiftUI AttributeGraph 崩溃。
    func detachQuietly() {
        self.canvas = nil
    }

    private func publishState() {
        self.canUndo = !self.undoStack.isEmpty
        self.canRedo = !self.redoStack.isEmpty
    }
}
