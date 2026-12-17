import Foundation
import SwiftUI

/// 自定义模板仓库：内置模板 + 用户自定义模板。
/// 自定义模板持久化到 QuillNote 根目录的 templates.json，与笔记本数据隔离。
final class TemplateStore: ObservableObject {
    @Published private(set) var customTemplates: [NotebookTemplate] = []

    private let fileManager = FileManager.default
    private let root: URL

    init() {
        let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = docs.appendingPathComponent("QuillNote", isDirectory: true)
        load()
    }

    private var templatesURL: URL { root.appendingPathComponent("templates.json") }

    private func load() {
        try? fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: templatesURL),
           let decoded = try? JSONDecoder().decode([NotebookTemplate].self, from: data) {
            customTemplates = decoded
        }
    }

    private func persist() {
        try? fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(customTemplates) {
            try? data.write(to: templatesURL, options: .atomic)
        }
    }

    /// 内置在前，自定义在后。
    var allTemplates: [NotebookTemplate] {
        NotebookTemplate.builtins + customTemplates
    }

    func template(with id: String) -> NotebookTemplate? {
        allTemplates.first { $0.id == id }
    }

    /// 新增自定义模板，返回落库后的实例（含生成的 id）。
    @discardableResult
    func add(name: String, cover: String, palette: String, page: String,
             paperSize: String = "a4", gridSpacing: Int = 40,
             lineSpacing: Int = 44) -> NotebookTemplate {
        let tpl = NotebookTemplate(id: UUID().uuidString, name: name, cover: cover,
                                   palette: palette, page: page, paperSize: paperSize,
                                   gridSpacing: gridSpacing, lineSpacing: lineSpacing,
                                   builtin: false)
        customTemplates.append(tpl)
        persist()
        return tpl
    }

    /// 覆盖式更新一个自定义模板。
    func update(_ template: NotebookTemplate) {
        guard !template.builtin else { return }
        if let idx = customTemplates.firstIndex(where: { $0.id == template.id }) {
            customTemplates[idx] = template
            persist()
        }
    }

    /// 删除自定义模板（内置模板不可删）。
    func deleteCustom(id: String) {
        customTemplates.removeAll { $0.id == id && !$0.builtin }
        persist()
    }
}
