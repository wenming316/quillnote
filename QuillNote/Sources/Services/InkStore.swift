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
    /// 背景原因：PKDrawing 的笔画坐标是绝对值。iPad 编辑时画布较大（如 900×1200），
    /// 备份恢复到 iPhone 后显示画布较小（如 390×550），底图会 scaledToFit 重新铺满，
    /// 但笔迹仍按原始大坐标 1:1 绘制，于是放大且错位（与正文对不上）。
    ///
    /// v2.32 关键修复：不再依赖 .canvas 记录的「录制尺寸」来判断是否需要变换。
    /// 原因是旧版本跨设备打开时会把「大坐标笔迹 + 小画布尺寸」配对写回，污染 .canvas，
    /// 导致 recorded≈displaySize 被误判为同坐标系而跳过归一化（这正是 v2.31 失效的原因）。
    /// 新的判据只看「笔迹自身的绘制边界」是否显著超出当前画布——这个信号不会被尺寸文件污染。
    /// 一旦判定为跨设备大坐标笔迹，映射比例从笔迹实际边界 + 底图宽高比推导，无需可信的 .canvas。
    ///
    /// - parameters:
    ///   - displaySize: 当前显示画布尺寸（point）。
    ///   - backgroundAspect: 底图宽高比（w/h）；文档/图片页传入实际比例，空白页传 nil（整块画布映射）。
    func load(pageID: UUID, displaySize: CGSize, backgroundAspect: CGFloat?) -> PKDrawing {
        let drawing = load(pageID: pageID)
        guard drawing.strokes.count > 0,
              displaySize.width > 4, displaySize.height > 4 else {
            return drawing
        }

        // 笔迹自身的绘制边界（不被 .canvas 污染的信号）。
        let inkBounds = drawing.bounds
        guard inkBounds.width > 1, inkBounds.height > 1 else { return drawing }

        let aspect = backgroundAspect ?? (displaySize.width / displaySize.height)
        let unit = CGSize(width: aspect > 0 ? aspect : 1, height: 1)

        // 目标：当前画布中底图的 aspectFit 矩形（笔迹应贴合它）。
        let dstFit = Self.aspectFitRect(unit, in: displaySize)
        guard dstFit.width > 1, dstFit.height > 1 else { return drawing }

        // 源：尝试用 .canvas 记录的画布推出底图矩形；仅当它明显大于当前画布时才可信
        // （说明确实是大屏录制、未被小屏覆盖写回）。
        var srcFit: CGRect? = nil
        if let recorded = canvasSize(for: pageID),
           recorded.width > displaySize.width * 1.15 || recorded.height > displaySize.height * 1.15 {
            srcFit = Self.aspectFitRect(unit, in: recorded)
        }

        // 判定是否需要跨设备归一化：
        //   A) 有可信的大屏录制尺寸 → 用它推导 srcFit；
        //   B) 无可信尺寸，但笔迹边界显著超出当前画布 → 从笔迹边界推导 srcFit。
        // 若两者都不成立，视为同坐标系，返回原样（零开销、旧笔记无副作用）。
        if srcFit == nil {
            let overW = inkBounds.maxX > displaySize.width * 1.12 || inkBounds.minX < -displaySize.width * 0.06
            let overH = inkBounds.maxY > displaySize.height * 1.12 || inkBounds.minY < -displaySize.height * 0.06
            guard overW || overH else { return drawing }
            // 用笔迹边界构造源底图矩形：笔迹通常写在页面可视区内，
            // 以其边界为基准、按底图宽高比扩展成一个完整的 aspectFit 矩形。
            srcFit = Self.enclosingFitRect(from: inkBounds, aspect: unit.width)
        }
        guard let source = srcFit, source.width > 1, source.height > 1 else { return drawing }

        let sx = dstFit.width / source.width
        let sy = dstFit.height / source.height
        let tx = dstFit.minX - source.minX * sx
        let ty = dstFit.minY - source.minY * sy

        // 近似单位变换（同设备/同尺寸）时不处理，避免累积浮点误差与无谓重建。
        if abs(sx - 1) < 0.01, abs(sy - 1) < 0.01,
           abs(tx) < 1, abs(ty) < 1 {
            return drawing
        }
        let transform = CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: tx, ty: ty)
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

    /// 由笔迹边界构造一个「完整底图矩形」：以边界中心为中心，按 aspect 扩展到至少包住笔迹，
    /// 用作跨设备映射的源坐标系（因 .canvas 尺寸不可信时的兜底）。
    private static func enclosingFitRect(from ink: CGRect, aspect: CGFloat) -> CGRect {
        let w = max(ink.width, ink.height * aspect)
        let h = w / max(aspect, 0.001)
        return CGRect(x: ink.midX - w / 2, y: ink.midY - h / 2, width: w, height: h)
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
