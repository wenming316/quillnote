import Foundation
import SwiftUI
import PencilKit

/// 连接 SwiftUI 工具栏与 PencilKit 画布的桥。
/// 撤销/重做直接用 PencilKit 原生 undoManager，比自维护快照栈可靠。
final class CanvasBridge: ObservableObject {
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    weak var canvas: PKCanvasView?

    func attach(_ canvas: PKCanvasView) {
        // PKCanvasView 的 undoManager 是只读的，由 PencilKit 内部提供；
        // 用户笔画会自动注册进去（与系统工具面板撤销按钮同源），无需也不能手动创建。
        self.canvas = canvas
        self.refresh()
    }

    func detach() {
        self.canvas = nil
        self.canUndo = false
        self.canRedo = false
    }

    func undo() {
        self.canvas?.undoManager?.undo()
        self.refresh()
    }

    func redo() {
        self.canvas?.undoManager?.redo()
        self.refresh()
    }

    /// 清屏：把清空前的笔迹注册为一步 undo，用户可撤销清屏。
    func clear() {
        guard let canvas = self.canvas else { return }
        let before = canvas.drawing
        canvas.undoManager?.registerUndo(withTarget: canvas) { target in
            target.drawing = before
        }
        canvas.drawing = PKDrawing()
        canvas.undoManager?.setActionName(String(localized: "清空本页"))
        self.refresh()
    }

    func refresh() {
        self.canUndo = self.canvas?.undoManager?.canUndo ?? false
        self.canRedo = self.canvas?.undoManager?.canRedo ?? false
    }
}
