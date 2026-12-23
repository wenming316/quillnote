import Foundation
import UIKit
import PencilKit

/// 手写笔迹持久化（P3 页面点坐标架构）。
///
/// 磁盘上的 `.pencil` 永远是「页面点坐标」（逻辑画布长边 1400）：落盘原样写、打开原样读，
/// 没有任何 toDevice / toLogical 改写，也没有设备适配迁移。
/// 屏幕缩放由自绘视口对整个页面视图做等比 transform 承担，因此反复开关、跨设备复制
/// 都不改变文件里的任何一个字节（幂等、零衰减）。
final class InkStore {
    private let fileManager = FileManager.default
    private let directory: URL

    init(directory: URL) {
        self.directory = directory
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    // MARK: - 页面点坐标系

    /// 逻辑画布长边（页面点），与 DocumentStore 背景渲染 targetWidth 同一基准。
    static let logicalLongSide: CGFloat = 1400

    /// 逻辑画布尺寸：比例取底图比例（文档/图片页），长边锁 logicalLongSide；
    /// 空白页（aspect=nil）用 A4 比例兜底。
    static func logicalCanvasSize(backgroundAspect: CGFloat?) -> CGSize {
        // 允许超长表格页等极端比例（真实宽高比可低至 0.02 以下）：
        // 页面逻辑尺寸必须与底图真实比例一致，否则纸面与底图比例不符会只显示局部。
        let raw = backgroundAspect ?? (595.0 / 842.0)
        let a = (raw.isFinite && raw > 0.02 && raw < 50) ? raw : (595.0 / 842.0)
        if a >= 1 {
            return CGSize(width: logicalLongSide, height: logicalLongSide / a)
        }
        return CGSize(width: logicalLongSide * a, height: logicalLongSide)
    }

    // MARK: - 路径

    private func url(for pageID: UUID) -> URL {
        directory.appendingPathComponent(pageID.uuidString + ".pencil")
    }

    private func metaURL(for pageID: UUID) -> URL {
        directory.appendingPathComponent(pageID.uuidString + ".inkmeta")
    }

    private func canvasURL(for pageID: UUID) -> URL {
        directory.appendingPathComponent(pageID.uuidString + ".canvas")
    }

    // MARK: - 读取 / 写入（页面点坐标，原样直存）

    /// 读取页面点坐标笔迹。任何异常返回空 drawing，绝不崩溃。
    func load(pageID: UUID) -> PKDrawing {
        guard let data = try? Data(contentsOf: url(for: pageID)),
              let drawing = try? PKDrawing(data: data) else {
            return PKDrawing()
        }
        return drawing
    }

    /// 供缩略图 / 导出 / 固化读取：与磁盘完全一致（数据层零改写，无须任何补偿）。
    func loadForDisplay(pageID: UUID) -> PKDrawing {
        load(pageID: pageID)
    }

    private func writeRaw(_ drawing: PKDrawing, pageID: UUID) {
        try? drawing.dataRepresentation().write(to: url(for: pageID), options: .atomic)
    }

    /// 原样保存页面点坐标笔迹。刷新笔记本 modifiedAt（备份 LWW 依据）。
    func save(_ drawing: PKDrawing, pageID: UUID) {
        writeRaw(drawing, pageID: pageID)
        markLogicalSchema(pageID)
        touchNotebook()
    }

    /// 兼容旧调用路径：新架构下显示尺寸/底图比例不参与落盘（坐标已是页面点）。
    func save(_ drawing: PKDrawing, pageID: UUID, displaySize: CGSize, backgroundAspect: CGFloat?) {
        save(drawing, pageID: pageID)
    }

    /// 兼容旧调用路径：原样返回页面点坐标笔迹。
    func load(pageID: UUID, displaySize: CGSize, backgroundAspect: CGFloat?, isBlank: Bool = false) -> PKDrawing {
        load(pageID: pageID)
    }

    /// 删除某页笔迹及配套文件。
    func remove(pageID: UUID) {
        try? fileManager.removeItem(at: url(for: pageID))
        try? fileManager.removeItem(at: canvasURL(for: pageID))
        try? fileManager.removeItem(at: metaURL(for: pageID))
    }

    // MARK: - 原始字节（复制 / 快照 / 恢复）

    func rawInkData(pageID: UUID) -> Data? {
        try? Data(contentsOf: url(for: pageID))
    }

    func writeRawInkData(_ data: Data?, pageID: UUID) {
        guard let data else { return }
        try? data.write(to: url(for: pageID), options: .atomic)
    }

    func rawCanvasData(pageID: UUID) -> Data? {
        try? Data(contentsOf: canvasURL(for: pageID))
    }

    func writeRawCanvasData(_ data: Data?, pageID: UUID) {
        guard let data else { return }
        try? data.write(to: canvasURL(for: pageID), options: .atomic)
    }

    private struct InkMeta: Codable { let schema: Int }

    func schemaMarkData(pageID: UUID) -> Data? {
        try? Data(contentsOf: metaURL(for: pageID))
    }

    func writeSchemaMark(_ data: Data?, pageID: UUID) {
        guard let data else { return }
        try? data.write(to: metaURL(for: pageID), options: .atomic)
    }

    private func markLogicalSchema(_ pageID: UUID) {
        guard let data = try? JSONEncoder().encode(InkMeta(schema: 3)) else { return }
        try? data.write(to: metaURL(for: pageID), options: .atomic)
    }

    func hasInk(pageID: UUID) -> Bool {
        fileManager.fileExists(atPath: url(for: pageID).path)
    }

    // MARK: - 页画布尺寸记录（导出/缩略图 1:1 对齐用）

    private struct CanvasSize: Codable { let w: Double; let h: Double }

    func saveCanvasSize(_ size: CGSize, pageID: UUID) {
        guard size.width > 0, size.height > 0 else { return }
        let box = CanvasSize(w: Double(size.width), h: Double(size.height))
        if let data = try? JSONEncoder().encode(box) {
            try? data.write(to: canvasURL(for: pageID), options: .atomic)
        }
    }

    func canvasSize(for pageID: UUID) -> CGSize? {
        guard let data = try? Data(contentsOf: canvasURL(for: pageID)),
              let box = try? JSONDecoder().decode(CanvasSize.self, from: data),
              box.w > 0, box.h > 0 else { return nil }
        return CGSize(width: box.w, height: box.h)
    }

    // MARK: - 笔记本时间戳

    /// 笔迹落盘即刷新所属笔记本 modifiedAt（纯文件 IO，销毁期调用也安全）。
    func touchNotebook() {
        let manifest = directory.appendingPathComponent("notebook.json")
        guard let data = try? Data(contentsOf: manifest),
              var note = try? JSONDecoder().decode(Notebook.self, from: data) else { return }
        note.modifiedAt = Date()
        if let out = try? JSONEncoder().encode(note) {
            try? out.write(to: manifest, options: .atomic)
        }
    }
}
