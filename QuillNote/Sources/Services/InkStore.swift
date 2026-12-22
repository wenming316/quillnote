import Foundation
import UIKit
import PencilKit

/// 手写笔迹持久化：每页一个 .pencil 文件，存于笔记本目录内。
///
/// v2.43 坐标系重构（跨设备错位根治）：
/// 旧版把「设备屏幕绝对坐标」直接写盘，iPad 大画布写的笔迹恢复到 iPhone 小画布后
/// 按比例放大错位；v2.31–2.33 试图在读取时用「笔迹边界 + 溢出阈值」猜测源画布反推，
/// 判据脆弱、不幂等，反复失效。
///
/// 新版改为设备无关的「逻辑坐标系」：
///  - 文档/图片页以「底图在画布中的 aspectFit 矩形」为锚，把笔迹归一化到固定逻辑画布
///    （长边 1400，比例 = 底图比例）。底图本身跨设备是同一张图，因此这套坐标恒定。
///  - 保存：设备坐标 → 逻辑坐标；加载：逻辑坐标 → 当前设备坐标。两个变换严格互逆、幂等。
///  - 备份里搬运的永远是逻辑坐标，恢复到任何分辨率都按目标设备 fit 矩形精确还原。
///  - 空白页没有设备无关锚点，保持原有「设备坐标直通」行为，不动它。
///  - 旧数据一次性迁移：用 .canvas 记录的旧画布尺寸作锚转到逻辑坐标，写 schema 标记避免重复。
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

    /// 把坐标变换烘焙进控制点（transform 归 .identity），走与套索相同的稳定渲染路径。
    /// 仅供旧数据一次性迁移与 loadForDisplay（identity 只兜最小线宽）使用；
    /// 编辑器加载/保存走 toDevice/toLogical（线宽同比缩放、严格互逆）。
    private static func apply(_ t: CGAffineTransform, to drawing: PKDrawing) -> PKDrawing {
        guard !drawing.strokes.isEmpty else { return drawing }
        return LassoService.transform(drawing, indices: Set(0..<drawing.strokes.count),
                                      by: t, minPointSize: Self.minVisiblePointSize)
    }

    /// 最小可见线宽（逻辑 point，仅供缩略图/导出/旧数据迁移兜底）。
    /// 取 3pt：把被 v3.34/v3.35 压到 1pt 的旧笔迹抬回可见。
    private static let minVisiblePointSize: CGFloat = 3.0

    /// 最小可见线宽（设备 point，仅加载显示方向兜底）。
    /// 保存方向不兜底、严格 ÷s 反变换 ⇒ 逻辑线宽收敛到 max(原值, 2/s)，
    /// 单调有界、一次收敛后往返完全幂等，不会重演 v3.34/35 的逐次衰减。
    private static let minDevicePointSize: CGFloat = 2.0

    /// 供缩略图 / 导出 / 固化读取：原始逻辑笔迹 + 兜最小可见线宽。
    /// 这三处直接用 `load(pageID:)`，不经 toDevice；v3.36 前被压细的旧笔迹在这里一并自愈，
    /// 否则主画布恢复了、缩略图却仍是空的（用户实测"连缩略栏也看不见"）。
    /// by=.identity 只做 clamp、不改几何，对已是 identity 的逻辑 drawing 安全。
    func loadForDisplay(pageID: UUID) -> PKDrawing {
        let drawing = load(pageID: pageID)
        guard !drawing.strokes.isEmpty else { return drawing }
        return Self.apply(.identity, to: drawing)
    }

    /// 设备坐标 → 逻辑坐标：把「设备画布里的底图 fit 矩形」映射到「铺满逻辑画布」。
    private static func toLogical(_ drawing: PKDrawing, displaySize: CGSize,
                                  backgroundAspect a: CGFloat) -> PKDrawing {
        let src = fittedRect(backgroundAspect: a, in: displaySize)
        let dst = CGRect(origin: .zero, size: logicalCanvasSize(backgroundAspect: a))
        guard src.width > 1, dst.width > 1 else { return drawing }
        guard displaySize.width > 4, displaySize.height > 4 else { return drawing }
        let s = dst.width / src.width
        let t = CGAffineTransform(a: s, b: 0, c: 0, d: s,
                                  tx: dst.minX - src.minX * s, ty: dst.minY - src.minY * s)
        // v3.41：保存方向线宽严格 ÷s（与 toDevice 的 ×s 互逆），不兜底。
        // 磁盘逻辑线宽设备无关；往返幂等，杜绝 v3.34/35 的「只缩一边」衰减。
        return LassoService.transform(drawing, indices: Set(0..<drawing.strokes.count),
                                      by: t, minPointSize: 0, pointSizeScale: 1 / s)
    }

    /// 逻辑坐标 → 设备坐标：把「铺满逻辑画布」映射回「当前设备画布里的底图 fit 矩形」。
    /// 与 toLogical 严格互逆。
    private static func toDevice(_ drawing: PKDrawing, displaySize: CGSize,
                                 backgroundAspect a: CGFloat) -> PKDrawing {
        let src = CGRect(origin: .zero, size: logicalCanvasSize(backgroundAspect: a))
        let dst = fittedRect(backgroundAspect: a, in: displaySize)
        guard src.width > 1, dst.width > 1 else { return drawing }
        guard displaySize.width > 4, displaySize.height > 4 else { return drawing }
        let s = dst.width / src.width
        let t = CGAffineTransform(a: s, b: 0, c: 0, d: s,
                                  tx: dst.minX - src.minX * s, ty: dst.minY - src.minY * s)
        // v3.41：加载方向线宽同比 ×s —— 同一笔迹在 iPad/iPhone 上「相对粗细」一致，
        // 根治小屏上笔迹几何缩小而线宽不变导致的「越小的屏越粗」。
        // 兜 2pt 设备最小线宽防细笔不可见；保存方向 ÷s 不兜底 ⇒ 收敛有界不衰减。
        return LassoService.transform(drawing, indices: Set(0..<drawing.strokes.count),
                                      by: t, minPointSize: minDevicePointSize, pointSizeScale: s)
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

    /// 兼容旧调用：原样写入（空白页直通使用）。
    func save(_ drawing: PKDrawing, pageID: UUID) {
        writeRaw(drawing, pageID: pageID)
        touchNotebook()
    }

    /// 编辑器保存：把当前设备坐标笔迹归一化为逻辑坐标写盘（文档/图片页）。
    /// 空白页（aspect=nil）直通，保持原有行为。
    func save(_ drawing: PKDrawing, pageID: UUID, displaySize: CGSize,
              backgroundAspect: CGFloat?) {
        guard let a = backgroundAspect, a > 0, displaySize.width > 4, displaySize.height > 4 else {
            writeRaw(drawing, pageID: pageID)
            saveCanvasSize(displaySize, pageID: pageID)
            touchNotebook()
            return
        }
        let logical = Self.toLogical(drawing, displaySize: displaySize, backgroundAspect: a)
        writeRaw(logical, pageID: pageID)
        markLogicalSchema(pageID)
        // 逻辑画布尺寸供导出器 1:1 复刻布局、精确对齐笔迹与底图。
        saveCanvasSize(Self.logicalCanvasSize(backgroundAspect: a), pageID: pageID)
        // v3.34：笔迹落盘即刷新笔记本时间戳，让备份/恢复的 LWW 比较可信。
        touchNotebook()
    }

    /// 编辑器加载：读逻辑坐标笔迹，映射回当前设备画布坐标系。
    /// 含旧数据一次性迁移（用 .canvas 记录的旧画布尺寸作锚）。
    /// v3.16：空白页也纳入逻辑坐标（锚=纸张比例），isBlank 决定旧数据迁移方式：
    /// 文档页旧笔迹锚在「底图 fit 矩形」，空白页旧笔迹铺满整块设备画布，
    /// 因此空白页迁移用整幅等比缩放，避免 fit 裁掉边缘笔画。
    func load(pageID: UUID, displaySize: CGSize, backgroundAspect: CGFloat?,
              isBlank: Bool = false) -> PKDrawing {
        var logical = load(pageID: pageID)
        guard let a = backgroundAspect, a > 0 else { return logical }

        // 旧格式（设备坐标）一次性迁移到逻辑坐标。
        if !logical.strokes.isEmpty && !hasLogicalSchema(pageID) {
            let oldDisplay = canvasSize(for: pageID) ?? logical.bounds.size
            if oldDisplay.width > 4, oldDisplay.height > 4 {
                if isBlank {
                    // 空白页：旧笔迹铺满整块设备画布 → 等比映射到逻辑画布（保留全部笔画并居中）。
                    let dst = Self.logicalCanvasSize(backgroundAspect: a)
                    let s = min(dst.width / oldDisplay.width, dst.height / oldDisplay.height)
                    let t = CGAffineTransform(a: s, b: 0, c: 0, d: s,
                                              tx: (dst.width - oldDisplay.width * s) / 2,
                                              ty: (dst.height - oldDisplay.height * s) / 2)
                    // 旧数据迁移写入逻辑坐标：与保存方向一致，对称兜最小线宽。
                    logical = Self.apply(t, to: logical)
                } else {
                    logical = Self.toLogical(logical, displaySize: oldDisplay, backgroundAspect: a)
                }
                writeRaw(logical, pageID: pageID)
            }
            markLogicalSchema(pageID)
            saveCanvasSize(Self.logicalCanvasSize(backgroundAspect: a), pageID: pageID)
        }

        guard displaySize.width > 4, displaySize.height > 4 else { return logical }
        return Self.toDevice(logical, displaySize: displaySize, backgroundAspect: a)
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
