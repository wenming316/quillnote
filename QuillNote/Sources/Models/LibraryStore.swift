import Foundation
import SwiftUI

/// 资料库：所有笔记本的增删改查与持久化。纯文件系统 + Codable，无 SwiftData。
/// 目录结构：Documents/QuillNote/notebooks/<uuid>/notebook.json + 资源文件
final class LibraryStore: ObservableObject {
    @Published private(set) var notebooks: [Notebook] = []
    @Published private(set) var isReady = false

    private let fileManager = FileManager.default
    private let root: URL

    init() {
        let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = docs.appendingPathComponent("QuillNote", isDirectory: true)
        load()
    }

    // MARK: - 路径

    private var notebooksDir: URL {
        root.appendingPathComponent("notebooks", isDirectory: true)
    }

    private func dir(for id: UUID) -> URL {
        notebooksDir.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func manifestURL(for id: UUID) -> URL {
        dir(for: id).appendingPathComponent("notebook.json")
    }

    // MARK: - 加载 / 保存

    private func load() {
        ensureDirs()
        var result: [Notebook] = []
        if let entries = try? fileManager.contentsOfDirectory(at: notebooksDir, includingPropertiesForKeys: nil) {
            for entry in entries where entry.pathExtension == "json" {
                if let data = try? Data(contentsOf: entry),
                   let note = try? JSONDecoder().decode(Notebook.self, from: data) {
                    result.append(note)
                }
            }
        }
        notebooks = result.sorted { $0.modifiedAt > $1.modifiedAt }
        isReady = true
    }

    private func ensureDirs() {
        try? fileManager.createDirectory(at: notebooksDir, withIntermediateDirectories: true)
    }

    private func persist(_ note: Notebook) {
        ensureDirs()
        let folder = dir(for: note.id)
        try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(note) {
            try? data.write(to: manifestURL(for: note.id), options: .atomic)
        }
    }

    private func refresh() {
        var result: [Notebook] = []
        if let entries = try? fileManager.contentsOfDirectory(at: notebooksDir, includingPropertiesForKeys: nil) {
            for entry in entries where entry.pathExtension == "json" {
                if let data = try? Data(contentsOf: entry),
                   let note = try? JSONDecoder().decode(Notebook.self, from: data) {
                    result.append(note)
                }
            }
        }
        notebooks = result.sorted { $0.modifiedAt > $1.modifiedAt }
    }

    // MARK: - 增删改

    @discardableResult
    func createNotebook(title: String = "", cover: CoverTemplate = .classic,
                        page: PageTemplate = .lined) -> Notebook {
        var note = Notebook(title: title, coverTemplate: cover.rawValue, pageTemplate: page.rawValue)
        note.pages = [Page()]
        persist(note)
        notebooks.insert(note, at: 0)
        return note
    }

    func update(_ note: Notebook) {
        var changed = note
        changed.modifiedAt = Date()
        persist(changed)
        if let idx = notebooks.firstIndex(where: { $0.id == changed.id }) {
            notebooks[idx] = changed
        }
        notebooks.sort { $0.modifiedAt > $1.modifiedAt }
    }

    /// 软删除：移入回收站。
    func moveToTrash(_ id: UUID) {
        guard var note = notebooks.first(where: { $0.id == id }) else { return }
        note.deletedAt = Date()
        update(note)
    }

    /// 从回收站恢复。
    func restore(_ id: UUID) {
        guard var note = notebooks.first(where: { $0.id == id }) else { return }
        note.deletedAt = nil
        update(note)
    }

    /// 彻底删除（含磁盘目录）。
    func deletePermanently(_ id: UUID) {
        try? fileManager.removeItem(at: dir(for: id))
        notebooks.removeAll { $0.id == id }
    }

    /// 清空回收站。
    func emptyTrash() {
        for note in notebooks where note.isTrashed {
            deletePermanently(note.id)
        }
    }

    // MARK: - 查询

    var activeNotebooks: [Notebook] { notebooks.filter { !$0.isTrashed } }
    var trashedNotebooks: [Notebook] { notebooks.filter { $0.isTrashed } }

    func notebook(with id: UUID) -> Notebook? { notebooks.first { $0.id == id } }

    /// 笔记本目录（供笔迹/资源读写）。
    func directory(for id: UUID) -> URL {
        let d = dir(for: id)
        try? fileManager.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
}
