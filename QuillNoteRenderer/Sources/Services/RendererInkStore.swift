import Foundation
import PencilKit
import Combine

/// 存储根目录：Documents/RendererLibrary/
enum RendererStore {
    static let root: URL = {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("RendererLibrary", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static var indexURL: URL {
        root.appendingPathComponent("library.json")
    }

    static func documentDirectory(for id: UUID) -> URL {
        let dir = root.appendingPathComponent(id.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

/// 笔迹存储：**只做原样读写**。
///
/// 与旧工程的 InkStore 不同：没有任何 toDevice / toLogical 坐标烘焙，
/// 也没有 schema 迁移。磁盘上永远是页面点坐标的 PKDrawing，
/// 换设备只是换渲染层缩放，数据一个字节都不改 → 天然幂等、反复开关不衰减。
final class RendererInkStore {
    private let directory: URL
    private let fm = FileManager.default

    init(directory: URL) {
        self.directory = directory
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func url(for pageID: UUID) -> URL {
        directory.appendingPathComponent(pageID.uuidString + ".pencil")
    }

    func load(pageID: UUID) -> PKDrawing {
        guard let data = try? Data(contentsOf: url(for: pageID)),
              let drawing = try? PKDrawing(data: data) else {
            return PKDrawing()
        }
        return drawing
    }

    func saveData(_ data: Data, pageID: UUID) {
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url(for: pageID), options: .atomic)
    }

    func save(_ drawing: PKDrawing, pageID: UUID) {
        saveData(drawing.dataRepresentation(), pageID: pageID)
    }

    func remove(pageID: UUID) {
        try? fm.removeItem(at: url(for: pageID))
    }
}

/// 笔迹落盘防抖：书写过程中 delegate 回调频繁，合并为 0.4s 一次原子写。
final class InkSaver: ObservableObject {
    let store: RendererInkStore
    private var work: DispatchWorkItem?
    private var pending: (id: UUID, data: Data)?

    init(store: RendererInkStore) {
        self.store = store
    }

    func schedule(pageID: UUID, drawing: PKDrawing) {
        pending = (pageID, drawing.dataRepresentation())
        work?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.flush()
        }
        work = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    func flush() {
        work?.cancel()
        work = nil
        guard let p = pending else { return }
        pending = nil
        store.saveData(p.data, pageID: p.id)
    }
}
