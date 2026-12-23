import Foundation
import SwiftUI
import UIKit

/// 画布上的一张浮动图片对象（区别于整页底图）。
/// 坐标用归一化 0~1（相对画布宽高），跨设备/尺寸稳定；width 为占画布宽度的比例，
/// aspect 为图片高/宽比，rotation 为旋转角度（度）。
struct ImageAnnotation: Codable, Identifiable, Equatable {
    var id: UUID
    var pageID: UUID
    /// 相对笔记本目录的图片路径（如 "assets/uuid.jpg"）。
    var assetFile: String
    var x: Double          // 中心点 x（0~1）
    var y: Double          // 中心点 y（0~1）
    var width: Double      // 宽度占画布比例（0~1）
    var aspect: Double     // 高/宽比（决定显示高度）
    var rotation: Double   // 旋转角度（度）

    init(id: UUID = UUID(), pageID: UUID, assetFile: String,
         x: Double = 0.5, y: Double = 0.5, width: Double = 0.35,
         aspect: Double = 1, rotation: Double = 0) {
        self.id = id
        self.pageID = pageID
        self.assetFile = assetFile
        self.x = x
        self.y = y
        self.width = width
        self.aspect = aspect
        self.rotation = rotation
    }
}

/// 浮动图片对象持久化：每本笔记本一个 images.json，图片二进制存 assets/ 子目录。
final class ImageAnnotationStore: ObservableObject {
    @Published private(set) var items: [ImageAnnotation] = []

    private let fileManager = FileManager.default
    private var directory: URL
    private var imagesCache: [String: UIImage] = [:]
    private let cacheLock = NSRecursiveLock()

    init(directory: URL) {
        self.directory = directory
        prepare()
        load()
    }

    /// @StateObject 初建时尚无笔记本目录，出现后重绑并重新载入。
    func rebind(directory: URL) {
        guard self.directory != directory else { return }
        self.directory = directory
        imagesCache.removeAll()
        prepare()
        load()
    }

    private var assetsDir: URL { directory.appendingPathComponent("assets", isDirectory: true) }
    private var indexURL: URL { directory.appendingPathComponent("images.json") }

    private func prepare() {
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: assetsDir, withIntermediateDirectories: true)
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([ImageAnnotation].self, from: data) else {
            items = []
            return
        }
        items = decoded
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    func items(for pageID: UUID) -> [ImageAnnotation] {
        items.filter { $0.pageID == pageID }
    }

    @discardableResult
    func add(_ item: ImageAnnotation) -> ImageAnnotation {
        items.append(item)
        persist()
        return item
    }

    func update(_ item: ImageAnnotation) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[idx] = item
        persist()
    }

    func remove(id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        removeAsset(relPath: item.assetFile)
        items.removeAll { $0.id == id }
        persist()
    }

    /// 删除某页全部图片对象及其图片文件（删页时用）。
    func remove(pageID: UUID) {
        let doomed = items.filter { $0.pageID == pageID }
        for item in doomed { removeAsset(relPath: item.assetFile) }
        items.removeAll { $0.pageID == pageID }
        persist()
    }

    // MARK: - 图片二进制

    /// 保存图片数据到 assets/ 目录，返回相对路径；失败返回 nil。
    @discardableResult
    func saveImageData(_ data: Data, ext: String = "jpg") -> String? {
        prepare()
        let name = UUID().uuidString + "." + (ext.isEmpty ? "jpg" : ext)
        let url = assetsDir.appendingPathComponent(name)
        guard (try? data.write(to: url, options: .atomic)) != nil else { return nil }
        return "assets/" + name
    }

    func imageData(for item: ImageAnnotation) -> Data? {
        try? Data(contentsOf: directory.appendingPathComponent(item.assetFile))
    }

    func image(for item: ImageAnnotation) -> UIImage? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let cached = imagesCache[item.assetFile] { return cached }
        guard let img = UIImage(contentsOfFile: directory.appendingPathComponent(item.assetFile).path) else {
            return nil
        }
        imagesCache[item.assetFile] = img
        return img
    }

    func removeAsset(relPath: String) {
        guard !relPath.isEmpty else { return }
        try? fileManager.removeItem(at: directory.appendingPathComponent(relPath))
        cacheLock.lock()
        imagesCache.removeValue(forKey: relPath)
        cacheLock.unlock()
    }
}

// MARK: - 页面剪贴板（缩略栏多选复制/粘贴）

/// 一页的完整快照：页元信息 + 笔迹 + 画布尺寸 + 笔迹坐标系标记 + 文字 + 图片（含二进制）。
struct PageSnapshot {
    var page: Page
    var inkData: Data?
    var canvasData: Data?
    /// 笔迹坐标系 schema 标记（新逻辑坐标系），粘贴时必须一并复制避免二次迁移。
    var inkSchemaData: Data?
    var texts: [TextAnnotation]
    var images: [(annotation: ImageAnnotation, data: Data?)]
}

/// 进程内页面剪贴板：复制后可在同一本或另一本笔记本里粘贴。
final class PageClipboard: ObservableObject {
    static let shared = PageClipboard()
    @Published private(set) var snapshots: [PageSnapshot] = []

    var hasContent: Bool { !snapshots.isEmpty }

    func copy(_ items: [PageSnapshot]) { self.snapshots = items }
    func clear() { self.snapshots = [] }
}
