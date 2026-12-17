import SwiftUI
import UniformTypeIdentifiers

/// 书架：显示所有未删除的笔记本，支持文件夹归档、视图模式、排序、新建、导入、删除。
struct LibraryView: View {
    @EnvironmentObject var library: LibraryStore

    // 0=大图标 1=中图标 2=小图标 3=列表；持久化视图模式与排序方式。
    @AppStorage("library.viewMode") private var viewMode = 1
    @AppStorage("library.sortMode") private var sortMode = 0

    @State private var showingNewSheet = false
    @State private var showingDocumentImporter = false
    @State private var path = NavigationPath()
    @State private var importMessage: String?

    @State private var folderFilter: FolderFilter = .all
    @State private var showingNewFolder = false
    @State private var newFolderName = ""
    @State private var renamingFolder: String?
    @State private var renameText = ""

    private enum FolderFilter: Hashable {
        case all, unfiled, folder(String)
    }

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                folderBar
                contentView
            }
            .navigationDestination(for: UUID.self) { id in
                if library.notebook(with: id) != nil {
                    EditorView(notebookID: id)
                }
            }
            .navigationDestination(for: LibraryRoute.self) { route in
                switch route {
                case .trash: TrashView()
                case .backup: BackupView()
                }
            }
            .navigationTitle(String(localized: "我的笔记"))
            .toolbar { toolbarContent }
            .sheet(isPresented: $showingNewSheet) { NewNotebookSheet() }
            .sheet(isPresented: $showingDocumentImporter) { documentImporter }
            .alert(String(localized: "导入"), isPresented: .init(
                get: { importMessage != nil },
                set: { if !$0 { importMessage = nil } }
            )) {
                Button(String(localized: "好"), role: .cancel) { importMessage = nil }
            } message: {
                Text(importMessage ?? "")
            }
            .alert(String(localized: "新建文件夹"), isPresented: $showingNewFolder) {
                TextField(String(localized: "文件夹名称"), text: $newFolderName)
                Button(String(localized: "取消"), role: .cancel) { newFolderName = "" }
                Button(String(localized: "创建")) {
                    if !library.createFolder(name: newFolderName) {
                        importMessage = String(localized: "文件夹已存在或名称为空")
                    }
                    newFolderName = ""
                }
            } message: {
                Text(String(localized: "输入文件夹名称，创建后可把笔记本移入。"))
            }
            .alert(String(localized: "重命名文件夹"), isPresented: .init(
                get: { renamingFolder != nil },
                set: { if !$0 { renamingFolder = nil } }
            )) {
                TextField(String(localized: "文件夹名称"), text: $renameText)
                Button(String(localized: "取消"), role: .cancel) { renamingFolder = nil }
                Button(String(localized: "保存")) {
                    if let old = renamingFolder { library.renameFolder(from: old, to: renameText) }
                    renamingFolder = nil
                }
            } message: {
                Text(String(localized: "修改文件夹名称，其中的笔记本会同步更新。"))
            }
        }
    }

    // MARK: - 计算属性

    private var displayedNotes: [Notebook] {
        let base: [Notebook]
        switch folderFilter {
        case .all:
            base = library.activeNotebooks
        case .unfiled:
            base = library.activeNotebooks.filter { ($0.folder ?? "").isEmpty }
        case .folder(let name):
            base = library.activeNotebooks.filter { $0.folder == name }
        }
        switch sortMode {
        case 1:  // 创建时间（新→旧）
            return base.sorted { $0.createdAt > $1.createdAt }
        case 2:  // 标题
            return base.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        default: // 修改时间（新→旧）
            return base.sorted { $0.modifiedAt > $1.modifiedAt }
        }
    }

    private var folderTitle: String {
        switch folderFilter {
        case .all: return String(localized: "我的笔记")
        case .unfiled: return String(localized: "未归档")
        case .folder(let name): return name
        }
    }

    // MARK: - 子视图

    @ViewBuilder
    private var folderBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip(String(localized: "全部笔记"), filter: .all)
                filterChip(String(localized: "未归档"), filter: .unfiled)
                ForEach(library.folders, id: \.self) { name in
                    filterChip(name, filter: .folder(name))
                        .contextMenu {
                            Button {
                                renamingFolder = name
                                renameText = name
                            } label: {
                                Label(String(localized: "重命名"), systemImage: "pencil")
                            }
                            Button(role: .destructive) {
                                library.deleteFolder(name)
                                if case .folder(let f) = folderFilter, f == name { folderFilter = .all }
                            } label: {
                                Label(String(localized: "删除文件夹"), systemImage: "folder.badge.minus")
                            }
                        }
                }
                Button {
                    showingNewFolder = true
                } label: {
                    Label(String(localized: "新建文件夹"), systemImage: "folder.badge.plus")
                        .font(.subheadline)
                }
                .buttonStyle(.bordered)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private func filterChip(_ title: String, filter: FolderFilter) -> some View {
        let selected: Bool = folderFilter == filter
        Button {
            folderFilter = filter
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "folder.fill").font(.caption)
                Text(title).font(.subheadline)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(selected ? Color.accentColor : Color.secondary.opacity(0.12), in: Capsule())
            .foregroundStyle(selected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var contentView: some View {
        if displayedNotes.isEmpty {
            emptyState
        } else if viewMode == 3 {
            notebookList
        } else {
            notebookGrid
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "book.closed")
                .font(.system(size: 60))
                .foregroundStyle(.secondary)
            Text(String(localized: "还没有笔记"))
                .font(.title2.weight(.semibold))
            Text(String(localized: "点右上角图标新建一本笔记"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button(String(localized: "新建笔记本")) { showingNewSheet = true }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private var notebookGrid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: gridMin), spacing: 16)], spacing: 16) {
                ForEach(displayedNotes) { note in
                    NavigationLink(value: note.id) {
                        NotebookCard(note: note, mode: viewMode)
                    }
                }
            }
            .padding()
        }
    }

    private var notebookList: some View {
        List {
            ForEach(displayedNotes) { note in
                NavigationLink(value: note.id) {
                    NotebookRow(note: note)
                }
            }
        }
        .listStyle(.plain)
    }

    private var gridMin: CGFloat {
        switch viewMode {
        case 0: return 240   // 大图标
        case 2: return 96    // 小图标
        default: return 150  // 中图标
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .navigationBarTrailing) {
            Menu {
                viewModeMenu
                sortMenu
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            Button { path.append(LibraryRoute.backup) } label: {
                Image(systemName: "externaldrive")
            }
            .accessibilityLabel(String(localized: "备份与恢复"))
            Button { path.append(LibraryRoute.trash) } label: {
                Image(systemName: "trash")
            }
            .accessibilityLabel(String(localized: "回收站"))
            Button { showingDocumentImporter = true } label: {
                Image(systemName: "doc.badge.plus")
            }
            .accessibilityLabel(String(localized: "导入文档"))
            Button { showingNewSheet = true } label: {
                Image(systemName: "square.and.pencil")
            }
            .accessibilityLabel(String(localized: "新建笔记"))
        }
    }

    @ViewBuilder
    private var viewModeMenu: some View {
        Section(String(localized: "视图")) {
            Button {
                viewMode = 0
            } label: {
                Label(String(localized: "大图标"), systemImage: viewMode == 0 ? "checkmark" : "square.grid.2x2")
            }
            Button { viewMode = 1 } label: {
                Label(String(localized: "中图标"), systemImage: viewMode == 1 ? "checkmark" : "square.grid.3x3")
            }
            Button { viewMode = 2 } label: {
                Label(String(localized: "小图标"), systemImage: viewMode == 2 ? "checkmark" : "square.grid.4x3.fill")
            }
            Button { viewMode = 3 } label: {
                Label(String(localized: "列表"), systemImage: viewMode == 3 ? "checkmark" : "list.bullet")
            }
        }
    }

    @ViewBuilder
    private var sortMenu: some View {
        Section(String(localized: "排序")) {
            Button { sortMode = 0 } label: {
                Label(String(localized: "按修改时间"), systemImage: sortMode == 0 ? "checkmark" : "clock")
            }
            Button { sortMode = 1 } label: {
                Label(String(localized: "按创建时间"), systemImage: sortMode == 1 ? "checkmark" : "calendar")
            }
            Button { sortMode = 2 } label: {
                Label(String(localized: "按标题"), systemImage: sortMode == 2 ? "checkmark" : "textformat")
            }
        }
    }

    private var documentImporter: some View {
        DocumentPickerView(
            onPick: { url in
                let ext = url.pathExtension.lowercased()
                guard EditorView.supportedDocumentExts.contains(ext) else {
                    importMessage = String(format: String(localized: "暂不支持格式 %@"), ext.isEmpty ? "—" : ext)
                    return
                }
                do {
                    let note = try library.createNotebook(fromDocument: url)
                    path.append(note.id)
                } catch let err as LocalizedError {
                    importMessage = err.errorDescription ?? String(localized: "导入失败")
                } catch {
                    importMessage = String(localized: "导入失败")
                }
            },
            onCancel: {}
        )
    }
}

/// 笔记本卡片（图标视图）。
private struct NotebookCard: View {
    let note: Notebook
    let mode: Int
    @EnvironmentObject var library: LibraryStore

    private var iconSize: CGFloat { mode == 0 ? 56 : (mode == 2 ? 24 : 40) }
    private var coverHeight: CGFloat { mode == 0 ? 180 : (mode == 2 ? 84 : 130) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.accentColor.opacity(0.15))
                Image(systemName: "book.closed.fill")
                    .font(.system(size: iconSize))
                    .foregroundStyle(Color.accentColor)
            }
            .frame(height: coverHeight)
            Text(note.title)
                .font(mode == 2 ? .caption.weight(.medium) : .subheadline.weight(.medium))
                .lineLimit(1)
            if mode != 2 {
                Text(note.modifiedAt, style: .date)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .contextMenu { cardMenu }
    }

    @ViewBuilder
    private var cardMenu: some View {
        Menu {
            ForEach(library.folders, id: \.self) { folder in
                Button(folder) { library.moveNotebook(note.id, to: folder) }
            }
            Button(String(localized: "移出到全部笔记")) { library.moveNotebook(note.id, to: nil) }
        } label: {
            Label(String(localized: "移动到文件夹"), systemImage: "folder")
        }
        Button(role: .destructive) {
            library.moveToTrash(note.id)
        } label: {
            Label(String(localized: "删除"), systemImage: "trash")
        }
    }
}

/// 笔记本列表行。
private struct NotebookRow: View {
    let note: Notebook
    @EnvironmentObject var library: LibraryStore

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "book.closed.fill")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(note.title).font(.subheadline.weight(.medium)).lineLimit(1)
                HStack(spacing: 6) {
                    Text(note.modifiedAt, style: .date)
                    if let f = note.folder, !f.isEmpty {
                        Text("· \(f)")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .contextMenu { rowMenu }
    }

    @ViewBuilder
    private var rowMenu: some View {
        Menu {
            ForEach(library.folders, id: \.self) { folder in
                Button(folder) { library.moveNotebook(note.id, to: folder) }
            }
            Button(String(localized: "移出到全部笔记")) { library.moveNotebook(note.id, to: nil) }
        } label: {
            Label(String(localized: "移动到文件夹"), systemImage: "folder")
        }
        Button(role: .destructive) {
            library.moveToTrash(note.id)
        } label: {
            Label(String(localized: "删除"), systemImage: "trash")
        }
    }
}

/// 新建笔记弹窗。
private struct NewNotebookSheet: View {
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var folder: String = ""

    var body: some View {
        NavigationStack {
            Form {
                Section(String(localized: "名称")) {
                    TextField(String(localized: "笔记本名称"), text: $title)
                }
                Section(String(localized: "文件夹")) {
                    Picker(String(localized: "归档到"), selection: $folder) {
                        Text(String(localized: "未归档")).tag("")
                        ForEach(library.folders, id: \.self) { name in
                            Text(name).tag(name)
                        }
                    }
                }
            }
            .navigationTitle(String(localized: "新建笔记本"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "取消")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "创建")) {
                        _ = library.createNotebook(title: title, folder: folder.isEmpty ? nil : folder)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
