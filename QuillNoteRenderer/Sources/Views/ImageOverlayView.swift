import SwiftUI
import UIKit

/// 浮动图片层：在画布上方叠加可点选、拖动、缩放、旋转的图片对象。
/// 仅在 imageMode 开启时接管手势（其余时间整层穿透，不挡手写）。
/// 坐标归一化，随整页缩放层一起变换，保证与画面精确对齐。
struct ImageOverlayView: View {
    let pageID: UUID
    @ObservedObject var store: ImageAnnotationStore
    let imageMode: Bool
    @Binding var selectedID: UUID?
    let onChange: (ImageAnnotation) -> Void
    let onDelete: (UUID) -> Void
    let onRequestCrop: (ImageAnnotation) -> Void
    /// 归一化坐标锚定到的文档版面矩形（相对本视图坐标系）。nil 表示铺满整个视图。
    /// v3.17：画布铺满可用区域后必须显式锚定文档版面，否则图片会相对导出错位。
    var contentFrame: CGRect? = nil

    var body: some View {
        GeometryReader { geo in
            let box = contentFrame ?? CGRect(origin: .zero, size: geo.size)
            let w = box.width
            let h = box.height
            ZStack {
                // 透明背景层：点空白处取消选中（置于图片之下，避免与图片点按冲突）。
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if imageMode { self.selectedID = nil }
                    }

                ForEach(store.items(for: pageID)) { item in
                    ImageAnnotationItemView(
                        item: item, width: w, height: h,
                        origin: CGPoint(x: box.minX, y: box.minY),
                        image: self.store.image(for: item),
                        interactive: imageMode,
                        selected: self.selectedID == item.id,
                        onSelect: { self.selectedID = item.id },
                        onChange: self.onChange,
                        onDelete: { self.onDelete(item.id) },
                        onRequestCrop: { self.onRequestCrop(item) }
                    )
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .allowsHitTesting(imageMode)
        }
    }
}

/// 单个浮动图片：显示 + 拖动/捏合缩放/旋转手势 + 选中边框与缩放手柄。
private struct ImageAnnotationItemView: View {
    let item: ImageAnnotation
    let width: CGFloat
    let height: CGFloat
    /// 版面矩形在本视图坐标系中的左上角，用于把归一化坐标平移到正确位置。
    var origin: CGPoint = .zero
    let image: UIImage?
    let interactive: Bool
    let selected: Bool
    let onSelect: () -> Void
    let onChange: (ImageAnnotation) -> Void
    let onDelete: () -> Void
    let onRequestCrop: () -> Void

    @State private var dragStart: CGPoint?
    @State private var scaleStart: Double?
    @State private var rotateStart: Double?

    private var dispW: CGFloat { max(24, width * CGFloat(item.width)) }
    private var dispH: CGFloat { max(24, dispW * CGFloat(max(0.05, item.aspect))) }

    var body: some View {
        let cx = origin.x + width * CGFloat(item.x)
        let cy = origin.y + height * CGFloat(item.y)

        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: dispW, height: dispH)
                    .clipped()
            } else {
                Rectangle().fill(Color.gray.opacity(0.25))
                    .frame(width: dispW, height: dispH)
            }

            if selected && interactive {
                RoundedRectangle(cornerRadius: 2)
                    .stroke(Color.accentColor, lineWidth: 2)
                    .frame(width: dispW, height: dispH)
            }
        }
        .rotationEffect(.degrees(item.rotation))
        .position(x: cx, y: cy)
        .contentShape(Rectangle())
        .onTapGesture {
            guard interactive else { return }
            self.onSelect()
        }
        .gesture(
            DragGesture()
                .onChanged { value in
                    guard interactive, selected else { return }
                    if self.dragStart == nil {
                        self.dragStart = CGPoint(x: item.x, y: item.y)
                    }
                    let base = self.dragStart!
                    var changed = item
                    changed.x = min(1, max(0, base.x + Double(value.translation.width / width)))
                    changed.y = min(1, max(0, base.y + Double(value.translation.height / height)))
                    self.onChange(changed)
                }
                .onEnded { _ in self.dragStart = nil }
        )
        .simultaneousGesture(
            MagnificationGesture()
                .onChanged { value in
                    guard interactive, selected else { return }
                    if self.scaleStart == nil { self.scaleStart = item.width }
                    let base = self.scaleStart ?? item.width
                    var changed = item
                    changed.width = min(1.4, max(0.08, base * Double(value)))
                    self.onChange(changed)
                }
                .onEnded { _ in self.scaleStart = nil }
        )
        .simultaneousGesture(
            RotationGesture()
                .onChanged { angle in
                    guard interactive, selected else { return }
                    if self.rotateStart == nil { self.rotateStart = item.rotation }
                    let base = self.rotateStart ?? item.rotation
                    var changed = item
                    changed.rotation = base + Double(angle.degrees)
                    self.onChange(changed)
                }
                .onEnded { _ in self.rotateStart = nil }
        )
        // 选中态工具条：裁剪 / 左转 / 右转 / 删除。
        .overlay(alignment: .top) {
            if selected && interactive {
                HStack(spacing: 10) {
                    Button { self.onRequestCrop() } label: {
                        Image(systemName: "crop").font(.system(size: 15))
                    }
                    Button { self.rotate(by: -90) } label: {
                        Image(systemName: "rotate.left").font(.system(size: 15))
                    }
                    Button { self.rotate(by: 90) } label: {
                        Image(systemName: "rotate.right").font(.system(size: 15))
                    }
                    Button(role: .destructive) {
                        self.onDelete()
                    } label: {
                        Image(systemName: "trash").font(.system(size: 15))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.regularMaterial, in: Capsule())
                .offset(y: -34)
                .fixedSize()
            }
        }
    }

    private func rotate(by delta: Double) {
        var changed = item
        changed.rotation = item.rotation + delta
        self.onChange(changed)
    }
}
