import Foundation
import UIKit
import PencilKit

/// 手写笔迹持久化：每页一个 .pencil 文件，存于笔记本目录内。
/// PencilKit 的 PKDrawing 原生支持 dataRepresentation / init(data:)，跨 iOS16.6 稳定。
final class InkStore {
    private let fileManager = FileManager.default
    private let directory: URL

    init(directory: URL) {
        self.directory = directory
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// 某页笔迹文件路径。文件名固定用页 id，稳定可预测。
    private func url(for pageID: UUID) -> URL {
        directory.appendingPathComponent(pageID.uuidString + ".pencil")
    }

    /// 读取笔迹；文件不存在或损坏时返回空画布，绝不抛错崩溃。
    func load(pageID: UUID) -> PKDrawing {
        guard let data = try? Data(contentsOf: url(for: pageID)),
              let drawing = try? PKDrawing(data: data) else {
            return PKDrawing()
        }
        return drawing
    }

    /// 跨设备兼容加载：把在「录制画布坐标系」里保存的笔迹，等比映射/平移到当前显示画布。
    ///
    /// 背景：PKDrawing 笔画坐标是绝对值。iPad 画布大（如 900×1200），恢复到 iPhone 后
    /// 画布小（如 390×550），底图会 scaledToFit 重新铺满，但笔迹仍按原始大坐标 1:1 绘制，
    /// 于是放大且错位。这里把「笔迹的实际绘制边界」等比映射回「当前画布里的底图 fit 矩形」，
    /// 使其重新贴合正文。
    ///
    /// v2.33 关键重写（前几版失效原因）：
    ///  1) 判定不再信任 .canvas 尺寸——它在旧版跨设备打开时会被「大坐标笔迹 + 小画布」配对污染；
    ///  2) 判定只看笔迹自身边界是否溢出当前画布，这是不会被污染的信号；
    ///  3) 源矩形直接取笔迹边界（写满页面的批注，其边界≈当时的底图矩形），不做二次扩展，
    ///     保证放大 2 倍的笔迹一定被压回当前页面范围；
    ///  4) 变换比例始终由「笔迹边界 → 当前底图 fit 矩形」推导，几何上必然生效。
    ///
    /// - parameters:
    ///   - displaySize: 当前显示画布尺寸（point，来自 GeometryReader，可靠）。
    ///   - backgroundAspect: 底图宽高比（w/h）；文档/图片页传实际比例，空白页传 nil。
    func load(pageID: UUID, displaySize: CGSize, backgroundAspect: CGFloat?) -> PKDrawing {
        let drawing = load(pageID: pageID)
        guard drawing.strokes.count > 0,
              displaySize.width > 4, displaySize.height > 4 else {
            return drawing
        }

        // 笔迹实际绘制边界（不被 .canvas 污染的信号）。
        let ink = drawing.bounds
        guard ink.width > 1, ink.height > 1 else { return drawing }

        let aspect = backgroundAspect ?? (displaySize.width / displaySize.height)
        let unit = CGSize(width: aspect > 0 ? aspect : 1, height: 1)

        // 目标：当前画布中底图的 aspectFit 矩形。
        let dst = Self.aspectFitRect(unit, in: displaySize)
        guard dst.width > 1, dst.height > 1 else { return drawing }

        // 判定：笔迹边界只要明显超出当前画布（任一方向）就归一化。
        // 阈值放宽到 2%，确保放大 2 倍、左侧裁切这类错位必定命中。
        let overflowX = ink.maxX > displaySize.width * 1.02 || ink.minX < -displaySize.width * 0.02
        let overflowY = ink.maxY > displaySize.height * 1.02 || ink.minY < -displaySize.height * 0.02
        guard overflowX || overflowY else { return drawing }

        // 源矩形直接用笔迹边界。放大错位时 ink 通常≈整页，映射到 dst 即可压回正文范围。
        // 为防止极端细长笔迹（只写了一竖）被误放大，取「笔迹边界」与「按底图比例包住笔迹的矩形」
        // 中更大的那个，保证缩放比例不会 >1（只缩小、不放大小笔迹）。
        var source = ink
        let aspectH = ink.width / max(aspect, 0.001)
        let aspectW = ink.height * aspect
        let coverW = max(ink.width, aspectW)
        let coverH = max(ink.height, aspectH)
        if coverW > source.width || coverH > source.height {
            source = CGRect(x: ink.midX - coverW / 2, y: ink.midY - coverH / 2,
                            width: coverW, height: coverH)
        }
        guard source.width > 1, source.height > 1 else { return drawing }

        let sx = dst.width / source.width
        let sy = dst.height / source.height
        // 只接受缩小（跨设备放大错位场景）；若算出的比例接近或大于 1，说明不是错位，跳过。
        guard sx < 0.98, sy < 0.98 else { return drawing }
        let tx = dst.minX - source.minX * sx
        let ty = dst.minY - source.minY * sy

        let transform = CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: tx, ty: ty)
        // 复用套索的笔迹变换实现（把变换烘焙进控制点、transform 保持 .identity），
        // 是本工程已验证的稳定路径，避免 PencilKit 原生 transform 的渲染问题。
        return LassoService.transform(drawing, indices: Set(0..<drawing.strokes.count), by: transform)
    }

    /// 等比适应并居中（与导出器 aspectFit 同规则）。
    private static func aspectFitRect(_ size: CGSize, in canvas: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return CGRect(origin: .zero, size: canvas) }
        let scale = min(canvas.width / size.width, canvas.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: canvas.width / 2 - w / 2, y: canvas.height / 2 - h / 2, width: w, height: h)
    }

    /// 保存笔迹，原子写入防损坏。
    func save(_ drawing: PKDrawing, pageID: UUID) {
        let data = drawing.dataRepresentation()
        try? data.write(to: url(for: pageID), options: .atomic)
    }

    /// 删除某页笔迹。
    func remove(pageID: UUID) {
        try? fileManager.removeItem(at: url(for: pageID))
        try? fileManager.removeItem(at: canvasURL(for: pageID))
    }

    /// 读取某页笔迹原始字节（复制页面时用），不存在返回 nil。
    func rawInkData(pageID: UUID) -> Data? {
        try? Data(contentsOf: url(for: pageID))
    }

    /// 写入某页笔迹原始字节（粘贴页面时用）。
    func writeRawInkData(_ data: Data?, pageID: UUID) {
        guard let data else { return }
        try? data.write(to: url(for: pageID), options: .atomic)
    }

    /// 读取某页画布尺寸原始字节（复制页面时用）。
    func rawCanvasData(pageID: UUID) -> Data? {
        try? Data(contentsOf: canvasURL(for: pageID))
    }

    /// 写入某页画布尺寸原始字节（粘贴页面时用）。
    func writeRawCanvasData(_ data: Data?, pageID: UUID) {
        guard let data else { return }
        try? data.write(to: canvasURL(for: pageID), options: .atomic)
    }

    /// 该页是否有笔迹。
    func hasInk(pageID: UUID) -> Bool {
        fileManager.fileExists(atPath: url(for: pageID).path)
    }

    // MARK: - 画布尺寸（导出对齐用）

    private struct CanvasSize: Codable { let w: Double; let h: Double }

    private func canvasURL(for pageID: UUID) -> URL {
        directory.appendingPathComponent(pageID.uuidString + ".canvas")
    }

    /// 记录该页编辑时的画布逻辑尺寸（point），供导出时复刻布局、精确对齐笔迹与底图。
    func saveCanvasSize(_ size: CGSize, pageID: UUID) {
        guard size.width > 0, size.height > 0 else { return }
        let box = CanvasSize(w: Double(size.width), h: Double(size.height))
        if let data = try? JSONEncoder().encode(box) {
            try? data.write(to: canvasURL(for: pageID), options: .atomic)
        }
    }

    /// 读取该页画布尺寸；旧数据（无记录）返回 nil，导出时用默认值兜底。
    func canvasSize(for pageID: UUID) -> CGSize? {
        guard let data = try? Data(contentsOf: canvasURL(for: pageID)),
              let box = try? JSONDecoder().decode(CanvasSize.self, from: data),
              box.w > 0, box.h > 0 else { return nil }
        return CGSize(width: box.w, height: box.h)
    }
}
