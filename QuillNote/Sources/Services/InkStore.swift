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
    /// 背景原因：PKDrawing 的笔画坐标是绝对值，绑定保存时的画布尺寸（记录于 .canvas）。
    /// iPad 编辑时画布较大（如 900×1200），备份恢复到 iPhone 后显示画布较小（如 390×550），
    /// 底图会 scaledToFit 重新铺满，但笔迹仍按原始大坐标 1:1 绘制，于是放大且错位（与正文对不上）。
    /// 这里按「底图在两画布里 aspectFit 的矩形」建立对应关系，对笔迹施加同一仿射变换，
    /// 使其在任意屏幕尺寸下都与等比铺满的底图重新对齐。同尺寸（同一设备）时返回原样，零开销。
    ///
    /// - parameters:
    ///   - displaySize: 当前显示画布尺寸（point）。
    ///   - backgroundAspect: 底图宽高比（w/h）；文档/图片页传入实际比例，空白页传 nil（整块画布映射）。
    func load(pageID: UUID, displaySize: CGSize, backgroundAspect: CGFloat?) -> PKDrawing {
        let drawing = load(pageID: pageID)
        guard drawing.strokes.count > 0,
              let recorded = canvasSize(for: pageID),
              recorded.width > 4, recorded.height > 4,
              displaySize.width > 4, displaySize.height > 4 else {
            return drawing
        }

        let transform: CGAffineTransform
        if let aspect = backgroundAspect, aspect > 0 {
            // 文档/图片页：按底图 aspectFit 矩形对应，保证笔迹贴合等比铺满的底图。
            let unit = CGSize(width: aspect, height: 1) // 只用宽高比，尺寸绝对值无关紧要
            let srcFit = Self.aspectFitRect(unit, in: recorded)
            let dstFit = Self.aspectFitRect(unit, in: displaySize)
            guard srcFit.width > 1, srcFit.height > 1 else { return drawing }
            let sx = dstFit.width / srcFit.width
            let sy = dstFit.height / srcFit.height
            let tx = dstFit.minX - srcFit.minX * sx
            let ty = dstFit.minY - srcFit.minY * sy
            transform = CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: tx, ty: ty)
        } else {
            // 空白页：整块画布等比映射（取宽度比，保持笔画形状不失真），垂直方向居中补偿。
            let s = displaySize.width / recorded.width
            let tx: CGFloat = 0
            let ty = (displaySize.height - recorded.height * s) / 2
            transform = CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: tx, ty: ty)
        }

        // 近似单位变换（同设备/同尺寸）时不处理，避免累积浮点误差与无谓重建。
        if abs(transform.a - 1) < 0.001, abs(transform.d - 1) < 0.001,
           abs(transform.tx) < 0.5, abs(transform.ty) < 0.5 {
            return drawing
        }
        // 复用套索的笔迹变换实现：它把变换烘焙进控制点坐标、保持 stroke.transform = .identity，
        // 是本工程已验证的稳定路径（PencilKit 原生 transform 在此前版本会触发渲染崩溃/缩放失效）。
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
