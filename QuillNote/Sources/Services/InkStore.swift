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
