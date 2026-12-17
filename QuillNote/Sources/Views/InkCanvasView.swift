import SwiftUI
import PencilKit

/// PencilKit 画布的 SwiftUI 包装。
/// - drawing: 当前页笔迹，外部传入与回写
/// - config: 画笔配置（种类/颜色/粗细），变化时重建工具
/// - onDrawingChanged: 笔迹变化回调，触发自动保存
struct InkCanvasView: UIViewRepresentable {
    @Binding var drawing: PKDrawing
    let config: PenConfig
    var onDrawingChanged: ((PKDrawing) -> Void)? = nil

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.drawing = drawing
        // .anyInput：手指与 Pencil 都能书写（iOS14+ 稳定）。
        canvas.drawingPolicy = .anyInput
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.tool = config.makeTool()
        canvas.delegate = context.coordinator
        canvas.alwaysBounceVertical = false
        canvas.bouncesZoom = false
        context.coordinator.lastConfig = config
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        // 配置变化（换笔/换色/换粗细）才重建工具，避免书写中被打断。
        if context.coordinator.lastConfig != config {
            canvas.tool = config.makeTool()
            context.coordinator.lastConfig = config
        }
        // 换页时外部 drawing 变化：数据不同才同步（书写过程中的回写数据相同，不会重置）。
        if canvas.drawing.dataRepresentation() != drawing.dataRepresentation() {
            canvas.drawing = drawing
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var parent: InkCanvasView
        var lastConfig: PenConfig?

        init(_ parent: InkCanvasView) {
            self.parent = parent
            self.lastConfig = parent.config
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            let newDrawing = canvasView.drawing
            parent.drawing = newDrawing
            parent.onDrawingChanged?(newDrawing)
        }
    }
}
