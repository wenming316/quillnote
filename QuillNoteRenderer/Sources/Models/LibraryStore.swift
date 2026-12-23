import Foundation
import SwiftUI

/// 资料库：所有笔记本的增删改查与持久化。纯文件系统 + Codable，无 SwiftData。
/// 目录结构：Documents/QuillNote/notebooks/<uuid>/notebook.json + 资源文件
final class LibraryStore: ObservableObject {
    @Published private(set) var notebooks: [Notebook] = []
    @Published private(set) var folders: [String] = []
    @Published private(set) var isReady = false

    private let fileManager = FileManager.default
    private let root: URL

    init() {
        let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = docs.appendingPathComponent("QuillNote", isDirectory: true)
        load()
    }

    private var foldersURL: URL { root.appendingPathComponent("folders.json") }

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
        notebooks = readAllNotebooks()
        loadFolders()
        isReady = true
    }

    // MARK: - 文件夹

    /// 读取文件夹定义，并合并笔记本中出现的 folder（兼容旧备份未含 folders.json 的情况）。
    private func loadFolders() {
        var names: [String] = []
        if let data = try? Data(contentsOf: foldersURL),
           let decoded = try? JSONDecoder().decode([String].self, from: data) {
            names = decoded
        }
        for note in notebooks {
            if let f = note.folder, !f.isEmpty, !names.contains(f) { names.append(f) }
        }
        folders = names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private func persistFolders() {
        ensureDirs()
        if let data = try? JSONEncoder().encode(folders) {
            try? data.write(to: foldersURL, options: .atomic)
        }
    }

    /// 新建文件夹（同名则失败）。
    @discardableResult
    func createFolder(name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !folders.contains(trimmed) else { return false }
        folders.append(trimmed)
        folders.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        persistFolders()
        return true
    }

    /// 重命名文件夹（同步更新其中的笔记本）。
    func renameFolder(from old: String, to new: String) {
        let trimmed = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != old, folders.contains(old), !folders.contains(trimmed) else { return }
        folders = folders.map { $0 == old ? trimmed : $0 }
        folders.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        persistFolders()
        for note in notebooks where note.folder == old {
            var changed = note
            changed.folder = trimmed
            update(changed)
        }
    }

    /// 删除文件夹（仅移除文件夹定义，里面的笔记本移为未归档，不删除笔记）。
    func deleteFolder(_ name: String) {
        folders.removeAll { $0 == name }
        persistFolders()
        for note in notebooks where note.folder == name {
            var changed = note
            changed.folder = nil
            update(changed)
        }
    }

    /// 重命名笔记本标题（仅改标题，不动磁盘目录 id）。
    func renameNotebook(_ id: UUID, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              var note = notebooks.first(where: { $0.id == id }) else { return }
        note.title = trimmed
        update(note)
    }

    /// 把笔记本移入文件夹；folder 为 nil 表示移出到“全部笔记”。
    func moveNotebook(_ id: UUID, to folder: String?) {
        guard var note = notebooks.first(where: { $0.id == id }) else { return }
        note.folder = folder
        update(note)
        loadFolders()
    }

    /// 某文件夹下的笔记本（未删除）。
    func notebooks(in folder: String?) -> [Notebook] {
        activeNotebooks.filter { $0.folder == folder }
    }

    /// 从每个 <uuid> 子目录里读取 notebook.json（文件实际存放位置）。
    private func readAllNotebooks() -> [Notebook] {
        var result: [Notebook] = []
        guard let entries = try? fileManager.contentsOfDirectory(
            at: notebooksDir, includingPropertiesForKeys: [.isDirectoryKey], options: []
        ) else { return [] }
        for entry in entries {
            let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }
            let manifest = entry.appendingPathComponent("notebook.json")
            if let data = try? Data(contentsOf: manifest),
               let note = try? JSONDecoder().decode(Notebook.self, from: data) {
                result.append(note)
            }
        }
        return result.sorted { $0.modifiedAt > $1.modifiedAt }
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
        notebooks = readAllNotebooks()
    }

    /// 供外部（如 NAS 恢复写盘后）强制从磁盘重载笔记本列表。
    func reloadFromDisk() {
        refresh()
        loadFolders()
    }

    /// 资料库根目录（供整库备份/恢复使用）。
    var storageRoot: URL { root }

    // MARK: - 增删改

    @discardableResult
    func createNotebook(title: String = "", cover: CoverTemplate = .classic,
                        palette: CoverPalette = .navy, page: PageTemplate = .lined,
                        paperSize: PaperSize = .a4, gridSpacing: Int = 40,
                        lineSpacing: Int = 44, folder: String? = nil) -> Notebook {
        var note = Notebook(title: title, coverTemplate: cover.rawValue,
                            coverPalette: palette.rawValue,
                            pageTemplate: page.rawValue,
                            paperSize: paperSize.rawValue,
                            gridSpacing: gridSpacing, lineSpacing: lineSpacing,
                            folder: folder)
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

    /// 从文档文件新建笔记本：文件名作标题，导入的每页作为文档页。
    /// 返回新建的笔记本；导入失败时抛错且不留下空本。
    @discardableResult
    func createNotebook(fromDocument url: URL) throws -> Notebook {
        // 先建标题拿 id，素材直接落在该本目录；导入失败则抛错，不留空本。
        var note = Notebook(title: url.deletingPathExtension().lastPathComponent)
        let store = DocumentStore(directory: dir(for: note.id))
        note.pages = try store.importDocument(url: url)
        persist(note)
        notebooks.insert(note, at: 0)
        return note
    }

    /// 从 epub 新建笔记本：文件名作标题，经 WebKit 渲染分页后作为文档页。
    /// 异步且在主线程落库；渲染失败时抛错且不留下空本。
    @MainActor
    @discardableResult
    func createNotebook(fromEpub url: URL) async throws -> Notebook {
        var note = Notebook(title: url.deletingPathExtension().lastPathComponent)
        let store = DocumentStore(directory: dir(for: note.id))
        note.pages = try await store.importEpub(url: url)
        persist(note)
        notebooks.insert(note, at: 0)
        return note
    }

    /// 从图片新建笔记本：文件名作标题，图片作为单页文档页。
    /// 导入失败时抛错且不留下空本。
    @discardableResult
    func createNotebook(fromImage url: URL) throws -> Notebook {
        var note = Notebook(title: url.deletingPathExtension().lastPathComponent)
        let store = DocumentStore(directory: dir(for: note.id))
        note.pages = [try store.importImage(url: url)]
        persist(note)
        notebooks.insert(note, at: 0)
        return note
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
