import SwiftUI
import PencilKit

/// 套索覆盖层：在画布上图章式叠加，负责画套索多边形、显示选中框与操作条。
/// 真正的笔迹增删改由 LassoService + CanvasBridge 完成，本视图只传递坐标与手势。
struct LassoOverlay: View {
    @ObservedObject var bridge: CanvasBridge
    @Binding var selection: Set<Int>
    @Binding var clipboard: PKDrawing?

    /// 关闭套索模式。
    let close: () -> Void
    /// 操作反馈提示。
    let notify: (String) -> Void

    @State private var lassoPoints: [CGPoint] = []
    @State private var isDrawingLasso = false
    @State private var gestureBase: PKDrawing?
    @State private var startLocation: CGPoint = .zero
    // 双指捏合缩放：scale 是相对手势起点的累积值，需固定基准 drawing 与中心。
    @State private var magnifyBase: PKDrawing?
    @State private var magnifyCenter: CGPoint = .zero
    @State private var isMagnifying = false
    // 旋转：手柄拖拽按与中心夹角换算，双指 RotationGesture 走累积角度。
    @State private var rotateBase: PKDrawing?
    @State private var rotateCenter: CGPoint = .zero
    @State private var rotateStartAngle: CGFloat = 0
    @State private var isRotating = false

    private var selectedBounds: CGRect? {
        LassoService.bounds(bridge.liveDrawing, indices: selection)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                // 套索绘制手势层（透明、铺满），置于最底层；选中框/手柄在其上优先接收手势。
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 4)
                            .onChanged { value in
                                // 双指捏合缩放时不画套索，避免与 MagnificationGesture 冲突。
                                guard !self.isMagnifying, !self.isRotating else { return }
                                if self.isDrawingLasso {
                                    self.lassoPoints.append(value.location)
                                } else {
                                    self.isDrawingLasso = true
                                    self.lassoPoints = [value.location]
                                }
                            }
                            .onEnded { value in
                                if self.isMagnifying || self.isRotating { return }
                                self.isDrawingLasso = false
                                let pts = self.lassoPoints.isEmpty ? [value.location] : self.lassoPoints
                                self.lassoPoints = []
                                let hits = LassoService.hitTest(self.bridge.liveDrawing, polygon: pts)
                                self.selection = hits
                                if hits.isEmpty {
                                    notify(String(localized: "未选中任何笔迹"))
                                } else {
                                    notify(String(format: String(localized: "已选中 %d 笔"), hits.count))
                                }
                            }
                    )

                // 套索轨迹（手指/笔拖动时实时描绘）。
                if isDrawingLasso, lassoPoints.count > 1 {
                    Path { path in
                        path.move(to: lassoPoints[0])
                        for p in lassoPoints.dropFirst() { path.addLine(to: p) }
                    }
                    .stroke(Color.accentColor.opacity(0.8),
                            style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .allowsHitTesting(false)
                }

                // 选中框 + 移动手势（位于套索层之上，优先接收手势）。
                if let box = selectedBounds, !selection.isEmpty {
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        .frame(width: box.width, height: box.height)
                        .position(x: box.midX, y: box.midY)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture()
                                .onChanged { value in
                                    guard !self.isMagnifying, !self.isRotating else { return }
                                    self.handleMoveChanged(value, in: box)
                                }
                                .onEnded { _ in self.endGesture() }
                        )
                        // 双指捏合缩放（套索选中后直接两指放大/缩小）。
                        .simultaneousGesture(
                            MagnificationGesture()
                                .onChanged { value in self.handleMagnify(value, in: box) }
                                .onEnded { _ in self.endMagnify() }
                        )
                        // 双指旋转（与缩放可同时识别）。
                        .simultaneousGesture(
                            RotationGesture()
                                .onChanged { angle in self.handleRotate(angle, in: box) }
                                .onEnded { _ in self.endRotate() }
                        )

                    // 右下角缩放手柄（单指备用）。
                    Image(systemName: "arrowtriangle.down.right.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(Color.accentColor)
                        .position(x: box.maxX, y: box.maxY)
                        .gesture(
                            DragGesture()
                                .onChanged { value in
                                    self.handleScaleChanged(value, in: box)
                                }
                                .onEnded { _ in self.endGesture() }
                        )

                    // 顶部中间旋转手柄（单指拖拽旋转）。
                    Image(systemName: "rotate.right")
                        .font(.system(size: 18))
                        .foregroundStyle(Color.accentColor)
                        .position(x: box.midX, y: box.minY - 20)
                        .gesture(
                            DragGesture()
                                .onChanged { value in
                                    self.handleRotateHandle(value, in: box)
                                }
                                .onEnded { _ in self.endRotate() }
                        )
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .overlay(alignment: .bottom) {
            lassoToolbar
                .padding(.bottom, 8)
        }
    }

    // MARK: - 手势

    private func handleMoveChanged(_ value: DragGesture.Value, in box: CGRect) {
        if gestureBase == nil {
            gestureBase = bridge.liveDrawing
            startLocation = value.startLocation
            bridge.beginGesture()
        }
        guard let base = gestureBase else { return }
        let dx = value.location.x - startLocation.x
        let dy = value.location.y - startLocation.y
        let t = CGAffineTransform(translationX: dx, y: dy)
        bridge.preview(LassoService.transform(base, indices: selection, by: t))
    }

    private func handleScaleChanged(_ value: DragGesture.Value, in box: CGRect) {
        if gestureBase == nil {
            gestureBase = bridge.liveDrawing
            startLocation = value.startLocation
            bridge.beginGesture()
        }
        guard let base = gestureBase, box.width > 0 else { return }
        // 水平位移映射为缩放比例：向右放大、向左缩小，限制在 0.3~3。
        let dx = value.location.x - startLocation.x
        let factor = max(0.3, min(3.0, 1.0 + dx / 200.0))
        let center = CGPoint(x: box.midX, y: box.midY)
        bridge.preview(LassoService.transform(base, indices: selection,
                                              by: LassoService.scaleTransform(factor: factor,
                                                                              around: center)))
    }

    /// 双指捏合缩放：value 为相对手势起点的累积倍率，始终基于固定基线换算，避免越缩越偏。
    private func handleMagnify(_ value: CGFloat, in box: CGRect) {
        isMagnifying = true
        if magnifyBase == nil {
            magnifyBase = bridge.liveDrawing
            magnifyCenter = CGPoint(x: box.midX, y: box.midY)
            bridge.beginGesture()
        }
        guard let base = magnifyBase else { return }
        let factor = max(0.2, min(6.0, value))
        bridge.preview(LassoService.transform(
            base, indices: selection,
            by: LassoService.scaleTransform(factor: factor, around: magnifyCenter)
        ))
    }

    private func endMagnify() {
        if magnifyBase != nil { bridge.endGesture() }
        magnifyBase = nil
        isMagnifying = false
    }

    private func endGesture() {
        // 捏合缩放/旋转由各自 end 独立收尾，避免移动手势 onEnded 提前结束历史记录。
        guard !isMagnifying, !isRotating else { return }
        if gestureBase != nil {
            bridge.endGesture()
            gestureBase = nil
        }
    }

    // MARK: - 旋转

    /// 双指旋转：value 为相对手势起点的累积角度。
    private func handleRotate(_ angle: Angle, in box: CGRect) {
        isRotating = true
        if rotateBase == nil {
            rotateBase = bridge.liveDrawing
            rotateCenter = CGPoint(x: box.midX, y: box.midY)
            bridge.beginGesture()
        }
        guard let base = rotateBase else { return }
        let a = CGFloat(angle.radians)
        bridge.preview(LassoService.transform(
            base, indices: selection,
            by: LassoService.rotationTransform(angle: a, around: rotateCenter)
        ))
    }

    /// 单指旋转手柄：按手柄当前位置与中心的夹角相对起始夹角换算。
    private func handleRotateHandle(_ value: DragGesture.Value, in box: CGRect) {
        if rotateBase == nil {
            rotateBase = bridge.liveDrawing
            rotateCenter = CGPoint(x: box.midX, y: box.midY)
            rotateStartAngle = angleOf(point: value.startLocation, around: rotateCenter)
            bridge.beginGesture()
        }
        isRotating = true
        guard let base = rotateBase else { return }
        let current = angleOf(point: value.location, around: rotateCenter)
        let delta = current - rotateStartAngle
        bridge.preview(LassoService.transform(
            base, indices: selection,
            by: LassoService.rotationTransform(angle: delta, around: rotateCenter)
        ))
    }

    private func angleOf(point: CGPoint, around center: CGPoint) -> CGFloat {
        atan2(point.y - center.y, point.x - center.x)
    }

    private func endRotate() {
        if rotateBase != nil { bridge.endGesture() }
        rotateBase = nil
        isRotating = false
    }

    // MARK: - 操作条

    private var lassoToolbar: some View {
        HStack(spacing: 8) {
            toolbarButton(String(localized: "剪切"), systemImage: "scissors") { cut() }
            toolbarButton(String(localized: "复制"), systemImage: "doc.on.doc") { copy() }
            toolbarButton(String(localized: "粘贴"), systemImage: "doc.on.clipboard") { paste() }
            toolbarButton(String(localized: "删除"), systemImage: "trash") { delete() }
            Divider().frame(height: 22)
            toolbarButton(String(localized: "全选"), systemImage: "square.dashed") { selectAll() }
            toolbarButton(String(localized: "退出套索"), systemImage: "xmark.circle") {
                selection = []
                close()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
    }

    private func toolbarButton(_ title: String, systemImage: String,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: systemImage).font(.system(size: 16))
                Text(title).font(.caption2)
            }
            .frame(minWidth: 44)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 操作

    private func currentDrawing() -> PKDrawing { bridge.liveDrawing }

    private func copy() {
        guard !selection.isEmpty else { notify(String(localized: "请先框选笔迹")); return }
        clipboard = LassoService.extract(currentDrawing(), indices: selection)
        notify(String(localized: "已复制"))
    }

    private func cut() {
        guard !selection.isEmpty else { notify(String(localized: "请先框选笔迹")); return }
        clipboard = LassoService.extract(currentDrawing(), indices: selection)
        bridge.commitExternal(LassoService.remove(currentDrawing(), indices: selection))
        selection = []
        notify(String(localized: "已剪切"))
    }

    private func paste() {
        guard let clip = clipboard, !clip.strokes.isEmpty else {
            notify(String(localized: "剪贴板为空"))
            return
        }
        let base = currentDrawing()
        let offset = LassoService.scaleTransform(factor: 1, around: .zero)
            .concatenating(CGAffineTransform(translationX: 24, y: 24))
        let moved = LassoService.transform(clip,
                                           indices: Set(0..<clip.strokes.count),
                                           by: offset)
        let merged = LassoService.append(base, moved)
        let firstNew = base.strokes.count
        bridge.commitExternal(merged)
        selection = Set(firstNew..<merged.strokes.count)
        notify(String(localized: "已粘贴"))
    }

    private func delete() {
        guard !selection.isEmpty else { notify(String(localized: "请先框选笔迹")); return }
        bridge.commitExternal(LassoService.remove(currentDrawing(), indices: selection))
        selection = []
        notify(String(localized: "已删除选中笔迹"))
    }

    private func selectAll() {
        let count = currentDrawing().strokes.count
        selection = Set(0..<count)
        notify(String(format: String(localized: "已选中 %d 笔"), count))
    }
}
