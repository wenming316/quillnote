import Foundation
import SwiftUI

/// 书架数据源：文档索引存 library.json，笔迹每页一个 .pencil（页面点坐标直存）。
final class RendererLibrary: ObservableObject {
    @Published private(set) var documents: [RendererDocument] = []
    private let fm = FileManager.default

    init() {
        load()
        seedDemoIfNeeded()
    }

    private func load() {
        guard let data = try? Data(contentsOf: RendererStore.indexURL),
              let docs = try? JSONDecoder().decode([RendererDocument].self, from: data) else {
            return
        }
        documents = docs
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(documents) {
            try? data.write(to: RendererStore.indexURL, options: .atomic)
        }
    }

    /// 首次启动写入一份「跨设备验证」示例：固定页面点笔迹，iPad/iPhone 打开同一页直接对比。
    private func seedDemoIfNeeded() {
        guard documents.isEmpty else { return }
        let demoPage = RendererPage(paper: .ruled)
        let blankPage = RendererPage(paper: .plain)
        let demo = RendererDocument(
            title: "跨设备验证 · 示例",
            pages: [demoPage, blankPage],
            createdAt: Date(),
            modifiedAt: Date(),
            isDemo: true
        )
        let store = RendererInkStore(directory: RendererStore.documentDirectory(for: demo.id))
        store.save(DemoInk.drawing(logicalSize: RendererGeometry.logicalSize), pageID: demoPage.id)
        documents = [demo]
        persist()
    }

    @discardableResult
    func createDocument(title: String) -> RendererDocument {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let doc = RendererDocument(
            title: trimmed.isEmpty ? "未命名笔记" : trimmed,
            pages: [RendererPage(paper: .ruled)],
            createdAt: Date(),
            modifiedAt: Date(),
            isDemo: false
        )
        _ = RendererStore.documentDirectory(for: doc.id)
        documents.insert(doc, at: 0)
        persist()
        return doc
    }

    func update(_ document: RendererDocument) {
        guard let index = documents.firstIndex(where: { $0.id == document.id }) else { return }
        documents[index] = document
        persist()
    }

    func delete(_ document: RendererDocument) {
        documents.removeAll { $0.id == document.id }
        try? fm.removeItem(at: RendererStore.documentDirectory(for: document.id))
        persist()
    }
}
