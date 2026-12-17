import Foundation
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
    }

    /// 该页是否有笔迹。
    func hasInk(pageID: UUID) -> Bool {
        fileManager.fileExists(atPath: url(for: pageID).path)
    }
}
