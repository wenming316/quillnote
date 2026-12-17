import SwiftUI
import PencilKit

/// PencilKit 画布的 SwiftUI 包装（防丢失版）。
/// 关键：coordinator 自己持有 save 闭包（创建时快照，稳定），
/// 并在 dismantleUIView（退出/换页销毁）时强制落盘，杜绝笔迹丢失。
struct InkCanvasView: UIViewRepresentable {
    let pageID: UUID
    let config: PenConfig
    let bridge: CanvasBridge
    /// 笔迹变化时回调（保存），由父视图传入；coordinator 持有稳定快照。
    /// canvasSize 为编辑时画布逻辑尺寸，供导出时精确复刻布局对齐笔迹与底图。
    let onSave: (PKDrawing, UUID, CGSize) -> Void
    /// 加载当前页笔迹。
    let load: (UUID) -> PKDrawing
    /// 套索模式开启时禁用画布绘制（由上层覆盖套索手势层）。
    var lassoActive: Bool = false

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        // 从磁盘加载本页笔迹——以 pageID 为准，不依赖外部 @State。
        let initial = self.load(self.pageID)
        canvas.drawing = initial
        canvas.drawingPolicy = .anyInput
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.tool = self.config.makeTool()
        canvas.delegate = context.coordinator
        canvas.alwaysBounceVertical = false
        canvas.bouncesZoom = false
        context.coordinator.lastConfig = self.config
        // 注入落盘回调：供套索/插入等程序化改动复用同一保存路径。
        let pageID = self.pageID
        let save = self.onSave
        self.bridge.saveHook = { drawing in
            save(drawing, pageID, canvas.bounds.size)
        }
        // 建立该页撤销基线：加载的笔迹作为起点，不进入撤销栈；历史按 pageID 隔离。
        self.bridge.attach(canvas, pageID: self.pageID, initial: initial)
        canvas.isUserInteractionEnabled = !self.lassoActive
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        // 仅在工具配置变化时换笔；绝不在这里回写 drawing（避免覆盖用户笔迹）。
        if context.coordinator.lastConfig != self.config {
            canvas.tool = self.config.makeTool()
            context.coordinator.lastConfig = self.config
        }
        // 套索模式切换：禁用/恢复画布交互，避免套索手势与手写冲突。
        if canvas.isUserInteractionEnabled == self.lassoActive {
            canvas.isUserInteractionEnabled = !self.lassoActive
        }
    }

    /// 视图销毁（退出编辑器 / 换页）时强制保存最终笔迹 —— 防丢失核心。
    /// 注意：此处只做纯文件保存 + 断开弱引用，绝不修改任何 @Published 状态，
    /// 否则会在 SwiftUI 销毁视图的过程中触发 AttributeGraph 更新而闪退。
    static func dismantleUIView(_ canvas: PKCanvasView, coordinator: Coordinator) {
        coordinator.save(canvas.drawing, canvas.bounds.size)
        // 带画布身份校验：只断开当前正绑定的画布，避免换页时旧画布误清新画布引用。
        coordinator.bridge.detachQuietly(canvas)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(pageID: self.pageID, bridge: self.bridge,
                    save: { drawing, size in self.onSave(drawing, self.pageID, size) })
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        let pageID: UUID
        let bridge: CanvasBridge
        let save: (PKDrawing, CGSize) -> Void
        var lastConfig: PenConfig?

        init(pageID: UUID, bridge: CanvasBridge, save: @escaping (PKDrawing, CGSize) -> Void) {
            self.pageID = pageID
            self.bridge = bridge
            self.save = save
        }

        /// 每次笔画变化：立即保存（防丢失）+ 记入撤销栈。
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            self.save(canvasView.drawing, canvasView.bounds.size)
            self.bridge.recordChange(canvasView.drawing)
        }
    }
}
