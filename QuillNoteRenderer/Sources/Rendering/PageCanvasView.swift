import SwiftUI
import PencilKit
import UIKit

/// 编辑器工具栏与渲染层之间的桥（撤销/重做按钮、缩放复位、HUD 数据）。
final class CanvasHost: ObservableObject {
    weak var viewport: PageViewportView?
    @Published var canUndo = false
    @Published var canRedo = false
    @Published var zoomPercent = 100

    func undo() { viewport?.undo() }
    func redo() { viewport?.redo() }
    func clear() { viewport?.clear() }
    func fit() { viewport?.fitToPage() }
    func flush() { viewport?.flushPending() }
}

/// SwiftUI 包装：一页 = 一个 PageViewportView。
/// 使用 `.id(page.id)` 保证换页时重建，makeUIView 里以初始 drawing 载入。
struct PageCanvasView: UIViewRepresentable {
    let logicalSize: CGSize
    let initialDrawing: PKDrawing
    let pen: RendererPen
    let paper: PaperKind
    let host: CanvasHost
    let onDrawingChanged: (PKDrawing) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator {
        var lastPen: RendererPen?
        var lastPaper: PaperKind?
        var onDrawingChanged: ((PKDrawing) -> Void)?
    }

    func makeUIView(context: Context) -> PageViewportView {
        let view = PageViewportView(logicalSize: logicalSize)
        view.paperStyle = paper
        view.apply(pen: pen)
        view.load(drawing: initialDrawing)

        context.coordinator.lastPen = pen
        context.coordinator.lastPaper = paper
        context.coordinator.onDrawingChanged = onDrawingChanged

        let host = self.host
        let coordinator = context.coordinator
        view.onDrawingChanged = { drawing in
            coordinator.onDrawingChanged?(drawing)
        }
        view.onHistoryChanged = { canUndo, canRedo in
            host.canUndo = canUndo
            host.canRedo = canRedo
        }
        view.onZoomChanged = { percent in
            host.zoomPercent = percent
        }
        host.viewport = view
        return view
    }

    func updateUIView(_ uiView: PageViewportView, context: Context) {
        context.coordinator.onDrawingChanged = onDrawingChanged
        if context.coordinator.lastPen != pen {
            context.coordinator.lastPen = pen
            uiView.apply(pen: pen)
        }
        if context.coordinator.lastPaper != paper {
            context.coordinator.lastPaper = paper
            uiView.paperStyle = paper
        }
    }
}
