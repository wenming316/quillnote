import Foundation
import UIKit
import PencilKit

/// 手写笔迹持久化：每页一个 .pencil 文件，存于笔记本目录内。
///
/// v3.40 坐标架构主迁移（OwlLuna 式，根治跨设备线宽/错位）：
///  - 磁盘、画布、撤销栈、导出里的 drawing **一律是页面点坐标（逻辑画布，长边 1400）**，
///    永不因设备尺寸变化被烘焙、缩放或改写。
///  - 设备适配不再改 PKStrokePoint，全部由画布的 `zoomScale = base × user` + `contentOffset`
///    承担（见 InkCanvasView.applyViewport）；PencilKit 按 zoomScale 重光栅化笔迹，
///    线宽天然与底图等比、任意缩放都清晰，磁盘数据零回写、完全幂等。
///  - 空白页同样纳入逻辑画布（锚 = 纸张比例），不再有设备坐标直通这一漏网之鱼。
///  - 旧数据一次性迁移：schema<2 的设备坐标笔迹用 .canvas 记录的旧画布尺寸作锚转到逻辑坐标，
///    写 schema 标记避免重复；schema≥2 的逻辑坐标笔迹直接可用，历史资产零改动。
///
/// 历史：v2.43 建立逻辑坐标；v3.34/v3.35 曾试图在加载/保存时缩放 point.size，导致细笔越用越细；
/// v3.36 回退为对称 3pt clamp 兜底；v3.40 彻底移除一切坐标烘焙与线宽兜底，改由 zoomScale 渲染。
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

    private func metaURL(for pageID: UUID) -> URL {
        directory.appendingPathComponent(pageID.uuidString + ".inkmeta")
    }

    // MARK: - 原始读写（磁盘字节，即逻辑坐标）

    /// 读取磁盘原始笔迹（文档/图片页为逻辑坐标，空白页为设备坐标）。绝不抛错崩溃。
    func load(pageID: UUID) -> PKDrawing {
        guard let data = try? Data(contentsOf: url(for: pageID)),
              let drawing = try? PKDrawing(data: data) else {
            return PKDrawing()
        }
        return drawing
    }

    /// 原子写入磁盘原始字节（迁移内部用）。
    private func writeRaw(_ drawing: PKDrawing, pageID: UUID) {
        try? drawing.dataRepresentation().write(to: url(for: pageID), options: .atomic)
    }

    // MARK: - 逻辑坐标系

    /// 逻辑画布长边（point），与 DocumentStore 背景渲染 targetWidth 一致。
    static let logicalLongSide: CGFloat = 1400

    /// 逻辑画布尺寸：比例取底图比例（文档/图片页），长边锁 logicalLongSide。
    /// 空白页（aspect=nil）用 A4 比例兜底。
    static func logicalCanvasSize(backgroundAspect: CGFloat?) -> CGSize {
        let a = (backgroundAspect != nil && backgroundAspect! > 0.05 && backgroundAspect! < 20)
            ? backgroundAspect! : (595.0 / 842.0)
        if a >= 1 {
            return CGSize(width: logicalLongSide, height: logicalLongSide / a)
        }
        return CGSize(width: logicalLongSide * a, height: logicalLongSide)
    }

    /// 等比适应并居中（与 AssetPageBackground 的 scaledToFit 同规则）。
    private static func aspectFitRect(_ size: CGSize, in canvas: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0, canvas.width > 0, canvas.height > 0 else {
            return CGRect(origin: .zero, size: canvas)
        }
        let scale = min(canvas.width / size.width, canvas.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: canvas.width / 2 - w / 2, y: canvas.height / 2 - h / 2, width: w, height: h)
    }

    /// 底图在「当前设备画布」中的 aspectFit 矩形 —— 与 AssetPageBackground 完全同规则。
    private static func fittedRect(backgroundAspect a: CGFloat, in display: CGSize) -> CGRect {
        aspectFitRect(CGSize(width: a, height: 1), in: display)
    }

    /// 对旧设备坐标笔迹执行一次性的几何迁移（transform 烘焙进控制点，transform 归 .identity）。
    /// 仅用于 schema<2 的历史数据一次性迁移；**不缩放 point.size、不 clamp 线宽**，
    /// 纯粹把坐标从旧设备画布映射到逻辑画布，线宽语义保持原样（由渲染期 zoomScale 保证等比）。
    private static func migrateGeometry(_ t: CGAffineTransform, of drawing: PKDrawing) -> PKDrawing {
        guard !drawing.strokes.isEmpty else { return drawing }
        return LassoService.transform(drawing, indices: Set(0..<drawing.strokes.count),
                                      by: t, minPointSize: 0)
    }

    /// 供缩略图 / 导出 / 固化读取：直通原始逻辑笔迹（v3.40 起不再 clamp、不再兜底）。
    /// 保留此入口是为了让导出/缩略图与画布显示的数据源完全同一份，杜绝三者不一致。
    func loadForDisplay(pageID: UUID) -> PKDrawing {
        load(pageID: pageID)
    }

    /// 旧设备坐标 → 逻辑坐标（一次性迁移专用）：把「旧设备画布里的底图 fit 矩形」映射到「铺满逻辑画布」。
    private static func legacyToLogical(_ drawing: PKDrawing, oldDisplay: CGSize,
                                        backgroundAspect a: CGFloat) -> PKDrawing {
        let src = fittedRect(backgroundAspect: a, in: oldDisplay)
        let dst = CGRect(origin: .zero, size: logicalCanvasSize(backgroundAspect: a))
        guard src.width > 1, dst.width > 1 else { return drawing }
        guard oldDisplay.width > 4, oldDisplay.height > 4 else { return drawing }
        let s = dst.width / src.width
        let t = CGAffineTransform(a: s, b: 0, c: 0, d: s,
                                  tx: dst.minX - src.minX * s, ty: dst.minY - src.minY * s)
        return migrateGeometry(t, of: drawing)
    }

    // MARK: - schema 标记（区分旧设备坐标 / 新逻辑坐标）

    private struct InkMeta: Codable { let schema: Int }

    private func hasLogicalSchema(_ pageID: UUID) -> Bool {
        guard let data = try? Data(contentsOf: metaURL(for: pageID)),
              let meta = try? JSONDecoder().decode(InkMeta.self, from: data) else { return false }
        return meta.schema >= 2
    }

    private func markLogicalSchema(_ pageID: UUID) {
        guard let data = try? JSONEncoder().encode(InkMeta(schema: 2)) else { return }
        try? data.write(to: metaURL(for: pageID), options: .atomic)
    }

    /// 页面复制/粘贴时携带 schema 标记数据（保证粘贴页不被二次迁移）。
    func schemaMarkData(pageID: UUID) -> Data? {
        try? Data(contentsOf: metaURL(for: pageID))
    }

    func writeSchemaMark(_ data: Data?, pageID: UUID) {
        guard let data else { return }
        try? data.write(to: metaURL(for: pageID), options: .atomic)
    }

    // MARK: - 保存 / 加载（编辑器调用）

    /// v3.34：笔迹每次落盘时刷新所属笔记本的 modifiedAt（纯文件 IO，不触碰任何 SwiftUI 状态）。
    /// 备份/恢复靠 notebook.json 的 modifiedAt 做时间戳比较（LWW，Last-Write-Wins）：
    /// 笔迹标记若不刷新它，备份包里的修改时间会陈旧，恢复端永远判定「不比本地新」而跳过，
    /// 于是另一台设备标记的笔迹无法被恢复。加页/文字等变更已由 LibraryStore.update 刷新，
    /// 唯独笔迹走的 save 路径漏了，这里补上。
    /// 直接读写磁盘文件，故在视图销毁期（dismantleUIView 触发的 save）调用也绝对安全。
    func touchNotebook() {
        let manifest = directory.appendingPathComponent("notebook.json")
        guard let data = try? Data(contentsOf: manifest),
              var note = try? JSONDecoder().decode(Notebook.self, from: data) else { return }
        note.modifiedAt = Date()
        if let out = try? JSONEncoder().encode(note) {
            try? out.write(to: manifest, options: .atomic)
        }
    }

    /// 兼容旧调用：原样写入（页复制/纯直通使用）。
    func save(_ drawing: PKDrawing, pageID: UUID) {
        writeRaw(drawing, pageID: pageID)
        touchNotebook()
    }

    /// 编辑器保存（v3.40）：drawing 已是逻辑坐标，直接写盘，不做任何坐标/线宽变换。
    /// 尺寸/比例参数仅用于记录逻辑画布尺寸与 schema 标记，不再参与笔迹计算。
    func save(_ drawing: PKDrawing, pageID: UUID, displaySize: CGSize,
              backgroundAspect: CGFloat?) {
        writeRaw(drawing, pageID: pageID)
        // 逻辑画布尺寸供导出器 1:1 复刻布局、精确对齐笔迹与底图。
        // 空白页（aspect=nil）用纸张 A4 比例兜底，纳入同一逻辑坐标体系。
        if let a = backgroundAspect, a > 0 {
            markLogicalSchema(pageID)
            saveCanvasSize(Self.logicalCanvasSize(backgroundAspect: a), pageID: pageID)
        } else {
            markLogicalSchema(pageID)
            saveCanvasSize(Self.logicalCanvasSize(backgroundAspect: nil), pageID: pageID)
        }
        // 笔迹落盘即刷新笔记本时间戳，让备份/恢复的 LWW 比较可信。
        touchNotebook()
    }

    /// 编辑器加载（v3.40）：直接返回逻辑坐标笔迹，供画布以 zoomScale 渲染，不做 toDevice 烘焙。
    /// 含 schema<2 旧设备坐标的一次性迁移（用 .canvas 记录的旧画布尺寸作锚）：
    /// 文档页旧笔迹锚在「底图 fit 矩形」，空白页旧笔迹铺满整块设备画布，
    /// 因此空白页迁移用整幅等比缩放，避免 fit 裁掉边缘笔画。
    /// 迁移后写回磁盘并打 schema 标记，之后所有读取都是零改写的直通。
    func load(pageID: UUID, displaySize: CGSize, backgroundAspect: CGFloat?,
              isBlank: Bool = false) -> PKDrawing {
        var logical = load(pageID: pageID)
        guard let a = backgroundAspect, a > 0 else { return logical }

        // 旧格式（设备坐标）一次性迁移到逻辑坐标；schema≥2 的逻辑笔迹零改写直通。
        if !logical.strokes.isEmpty && !hasLogicalSchema(pageID) {
            let oldDisplay = canvasSize(for: pageID) ?? logical.bounds.size
            if oldDisplay.width > 4, oldDisplay.height > 4 {
                if isBlank {
                    let dst = Self.logicalCanvasSize(backgroundAspect: a)
                    let s = min(dst.width / oldDisplay.width, dst.height / oldDisplay.height)
                    let t = CGAffineTransform(a: s, b: 0, c: 0, d: s,
                                              tx: (dst.width - oldDisplay.width * s) / 2,
                                              ty: (dst.height - oldDisplay.height * s) / 2)
                    logical = Self.migrateGeometry(t, of: logical)
                } else {
                    logical = Self.legacyToLogical(logical, oldDisplay: oldDisplay, backgroundAspect: a)
                }
                writeRaw(logical, pageID: pageID)
            }
            markLogicalSchema(pageID)
            saveCanvasSize(Self.logicalCanvasSize(backgroundAspect: a), pageID: pageID)
        }

        return logical
    }

    /// 删除某页笔迹及配套文件。
    func remove(pageID: UUID) {
        try? fileManager.removeItem(at: url(for: pageID))
        try? fileManager.removeItem(at: canvasURL(for: pageID))
        try? fileManager.removeItem(at: metaURL(for: pageID))
    }

    /// 读取某页笔迹原始字节（复制页面时用）。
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

    /// 记录该页画布逻辑尺寸（point）。文档/图片页存逻辑画布尺寸；空白页存设备尺寸。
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
