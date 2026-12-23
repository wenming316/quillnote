import SwiftUI
import UniformTypeIdentifiers

/// 文件夹导航目标（点击窗口内的文件夹卡片进入）。
private struct FolderRoute: Hashable {
    let name: String
}

/// 统一排序。
private func sortedNotes(_ input: [Notebook], sortMode: Int) -> [Notebook] {
    switch sortMode {
    case 1:  // 创建时间（新→旧）
        return input.sorted { $0.createdAt > $1.createdAt }
    case 2:  // 标题
        return input.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    default: // 修改时间（新→旧）
        return input.sorted { $0.modifiedAt > $1.modifiedAt }
    }
}

/// 模糊匹配（v3.41 书架搜索）：忽略大小写与变音符号；
/// 优先「包含」命中，其次「子序列」命中（输入的字按顺序散落在标题中，如「学习记」命中「学习笔记」）。
private func fuzzyMatch(_ query: String, in text: String) -> Bool {
    let q = query.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let t = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
    guard !q.isEmpty else { return false }
    if t.contains(q) { return true }
    // 子序列匹配：查询串每个字符按顺序出现在标题中即可。
    var idx = t.startIndex
    for ch in q {
        guard let found = t[idx...].firstIndex(of: ch) else { return false }
        idx = t.index(after: found)
    }
    return true
}

/// 书架：窗口内混排显示文件夹与笔记本，支持点击文件夹进入、视图模式、排序、新建、导入、删除。
struct LibraryView: View {
    @EnvironmentObject var library: LibraryStore

    // 0=大图标 1=中图标 2=小图标 3=列表；持久化视图模式与排序方式。
    @AppStorage("library.viewMode") private var viewMode = 1
    @AppStorage("library.sortMode") private var sortMode = 0

    @State private var showingNewSheet = false
    @State private var showingDocumentImporter = false
    @State private var path = NavigationPath()
    @State private var importMessage: String?
    @State private var isImportingEpub = false
    @State private var epubProgress = ""

    @State private var showingNewFolder = false
    @State private var showVersionHistory = false
    @State private var newFolderName = ""
    @State private var renamingFolder: String?
    @State private var renameText = ""
    @State private var renamingNote: UUID?
    @State private var noteRenameText = ""

    /// 书架搜索词（v3.41）：非空时以搜索结果列表替换书架内容，跨全部文件夹匹配。
    @State private var searchText = ""

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 搜索结果：全部未删除笔记（含文件夹内）按模糊匹配过滤；
    /// 「包含」命中排在「子序列」命中之前，同级按修改时间新→旧。
    private var searchResults: [Notebook] {
        let q = trimmedQuery
        guard !q.isEmpty else { return [] }
        let folded = q.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        return library.activeNotebooks
            .filter { fuzzyMatch(q, in: $0.title) }
            .sorted { a, b in
                let aContains = a.title.folding(options: [.diacriticInsensitive, .caseInsensitive],
                                                locale: .current).contains(folded)
                let bContains = b.title.folding(options: [.diacriticInsensitive, .caseInsensitive],
                                                locale: .current).contains(folded)
                if aContains != bContains { return aContains }
                return a.modifiedAt > b.modifiedAt
            }
    }

    /// 根目录只显示未归档的笔记，已归档笔记进入对应文件夹查看。
    private var rootNotes: [Notebook] {
        let base = library.activeNotebooks.filter { ($0.folder ?? "").isEmpty }
        return sortedNotes(base, sortMode: sortMode)
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if trimmedQuery.isEmpty {
                    LibraryCollection(
                        folders: library.folders,
                        notes: rootNotes,
                        viewMode: viewMode,
                        sortMode: sortMode,
                        showFolders: true,
                        onOpenFolder: { name in path.append(FolderRoute(name: name)) },
                        onRenameFolder: { name in renamingFolder = name; renameText = name },
                        onDeleteFolder: { name in library.deleteFolder(name) },
                        onRenameNotebook: { note in renamingNote = note.id; noteRenameText = note.title },
                        onNewNotebook: { showingNewSheet = true }
                    )
                } else {
                    searchResultsList
                }
            }
            .searchable(text: $searchText,
                        placement: .navigationBarDrawer(displayMode: .always),
                        prompt: String(localized: "搜索笔记名称"))
            .navigationDestination(for: FolderRoute.self) { route in
                FolderNotesView(name: route.name, viewMode: viewMode, sortMode: sortMode)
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
            .sheet(isPresented: $showVersionHistory) { VersionHistoryView() }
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
            .alert(String(localized: "重命名笔记本"), isPresented: .init(
                get: { renamingNote != nil },
                set: { if !$0 { renamingNote = nil } }
            )) {
                TextField(String(localized: "笔记本名称"), text: $noteRenameText)
                Button(String(localized: "取消"), role: .cancel) { renamingNote = nil }
                Button(String(localized: "保存")) {
                    if let id = renamingNote { library.renameNotebook(id, to: noteRenameText) }
                    renamingNote = nil
                }
            } message: {
                Text(String(localized: "输入新的笔记本名称。"))
            }
            .overlay {
                if isImportingEpub {
                    ZStack {
                        Color.black.opacity(0.35).ignoresSafeArea()
                        VStack(spacing: 16) {
                            ProgressView().scaleEffect(1.3)
                            Text(epubProgress)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                        }
                        .padding(.horizontal, 28)
                        .padding(.vertical, 22)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    }
                }
            }
        }
        .onOpenURL { url in
            self.handleIncomingURL(url)
        }
    }

    /// 搜索结果列表：点击任意结果直接打开该笔记（复用 UUID 导航目的地）。
    @ViewBuilder
    private var searchResultsList: some View {
        if searchResults.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 44))
                    .foregroundStyle(.secondary)
                Text(String(format: String(localized: "没有找到与「%@」匹配的笔记"), trimmedQuery))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
        } else {
            List {
                Section {
                    ForEach(searchResults) { note in
                        NavigationLink(value: note.id) {
                            NotebookRow(note: note, onRename: {
                                renamingNote = note.id; noteRenameText = note.title
                            })
                        }
                    }
                } header: {
                    Text(String(format: String(localized: "%d 个结果"), searchResults.count))
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .navigationBarTrailing) {
            Menu {
                folderActionsMenu
                viewModeMenu
                sortMenu
                Section {
                    Button {
                        showVersionHistory = true
                    } label: {
                        Label(String(format: String(localized: "版本历史 %@"), AppVersion.display),
                              systemImage: "info.circle")
                    }
                }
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
    private var folderActionsMenu: some View {
        Section(String(localized: "文件夹")) {
            Button { showingNewFolder = true } label: {
                Label(String(localized: "新建文件夹"), systemImage: "folder.badge.plus")
            }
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

    /// 接收其他 App 通过分享面板 / “打开方式”传来的文件，导入为笔记本并自动打开。
    private func handleIncomingURL(_ url: URL) {
        guard url.isFileURL, !self.isImportingEpub else { return }
        let ext = url.pathExtension.lowercased()
        let isDocument = EditorView.supportedDocumentExts.contains(ext)
        let isImage = EditorView.supportedImageExts.contains(ext)
        guard isDocument || isImage else {
            self.importMessage = String(format: String(localized: "暂不支持格式 %@"),
                                        ext.isEmpty ? "—" : ext)
            return
        }

        // 外部 App 传入的 URL 通常需要安全作用域授权；整个导入期间保持访问。
        let accessing = url.startAccessingSecurityScopedResource()
        self.isImportingEpub = true
        self.epubProgress = ext == "epub"
            ? String(localized: "正在转换 epub，请稍候…")
            : String(localized: "正在导入文件，请稍候…")
        let lib = self.library

        Task { @MainActor in
            let result: Result<Notebook, Error>
            do {
                let note: Notebook
                if ext == "epub" {
                    note = try await lib.createNotebook(fromEpub: url)
                } else if isDocument {
                    note = try lib.createNotebook(fromDocument: url)
                } else {
                    note = try lib.createNotebook(fromImage: url)
                }
                result = .success(note)
            } catch {
                result = .failure(error)
            }
            if accessing { url.stopAccessingSecurityScopedResource() }

            self.isImportingEpub = false
            switch result {
            case .success(let note):
                self.path.append(note.id)
            case .failure(let err):
                self.importMessage = (err as? LocalizedError)?.errorDescription
                    ?? String(localized: "导入失败")
            }
        }
    }

    private var documentImporter: some View {
        DocumentPickerView(
            onPick: { url in
                let ext = url.pathExtension.lowercased()
                guard ext == "epub" || EditorView.supportedDocumentExts.contains(ext) else {
                    importMessage = String(format: String(localized: "暂不支持格式 %@"), ext.isEmpty ? "—" : ext)
                    return
                }
                if ext == "epub" {
                    // epub 需 WebKit 渲染，耗时较长：异步转换 + 进度遮罩 + 防重复点击。
                    guard !isImportingEpub else { return }
                    isImportingEpub = true
                    epubProgress = String(localized: "正在转换 epub，请稍候…")
                    let lib = library
                    Task {
                        let result: Result<Notebook, Error>
                        do {
                            let note = try await lib.createNotebook(fromEpub: url)
                            result = .success(note)
                        } catch {
                            result = .failure(error)
                        }
                        await MainActor.run {
                            isImportingEpub = false
                            switch result {
                            case .success(let note):
                                path.append(note.id)
                            case .failure(let err):
                                importMessage = (err as? LocalizedError)?.errorDescription
                                    ?? String(localized: "epub 导入失败")
                            }
                        }
                    }
                } else {
                    do {
                        let note = try library.createNotebook(fromDocument: url)
                        path.append(note.id)
                    } catch let err as LocalizedError {
                        importMessage = err.errorDescription ?? String(localized: "导入失败")
                    } catch {
                        importMessage = String(localized: "导入失败")
                    }
                }
            },
            onCancel: {}
        )
    }
}

/// 某个文件夹内的笔记页面（从窗口内文件夹卡片进入）。
private struct FolderNotesView: View {
    let name: String
    let viewMode: Int
    let sortMode: Int
    @EnvironmentObject var library: LibraryStore
    @State private var showingNewSheet = false
    @State private var renamingNote: UUID?
    @State private var noteRenameText = ""

    private var notes: [Notebook] {
        let base = library.activeNotebooks.filter { $0.folder == name }
        return sortedNotes(base, sortMode: sortMode)
    }

    var body: some View {
        LibraryCollection(
            folders: [],
            notes: notes,
            viewMode: viewMode,
            sortMode: sortMode,
            showFolders: false,
            onRenameNotebook: { note in renamingNote = note.id; noteRenameText = note.title },
            onNewNotebook: { showingNewSheet = true }
        )
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { showingNewSheet = true } label: {
                    Image(systemName: "square.and.pencil")
                }
                .accessibilityLabel(String(localized: "新建笔记"))
            }
        }
        .sheet(isPresented: $showingNewSheet) {
            NewNotebookSheet(initialFolder: name)
        }
        .alert(String(localized: "重命名笔记本"), isPresented: .init(
            get: { renamingNote != nil },
            set: { if !$0 { renamingNote = nil } }
        )) {
            TextField(String(localized: "笔记本名称"), text: $noteRenameText)
            Button(String(localized: "取消"), role: .cancel) { renamingNote = nil }
            Button(String(localized: "保存")) {
                if let id = renamingNote { library.renameNotebook(id, to: noteRenameText) }
                renamingNote = nil
            }
        } message: {
            Text(String(localized: "输入新的笔记本名称。"))
        }
    }
}

/// 窗口内容：网格/列表中混排显示文件夹卡片与笔记本。
private struct LibraryCollection: View {
    let folders: [String]
    let notes: [Notebook]
    let viewMode: Int
    let sortMode: Int
    let showFolders: Bool
    var onOpenFolder: (String) -> Void = { _ in }
    var onRenameFolder: ((String) -> Void)? = nil
    var onDeleteFolder: ((String) -> Void)? = nil
    var onRenameNotebook: ((Notebook) -> Void)? = nil
    var onNewNotebook: (() -> Void)? = nil

    @EnvironmentObject var library: LibraryStore

    private var isEmpty: Bool { notes.isEmpty && (!showFolders || folders.isEmpty) }

    var body: some View {
        Group {
            if isEmpty {
                emptyState
            } else if viewMode == 3 {
                listContent
            } else {
                gridContent
            }
        }
    }

    private var gridMin: CGFloat {
        switch viewMode {
        case 0: return 240   // 大图标
        case 2: return 96    // 小图标
        default: return 150  // 中图标
        }
    }

    @ViewBuilder
    private var gridContent: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: gridMin), spacing: 16)], spacing: 16) {
                if showFolders {
                    ForEach(folders, id: \.self) { name in
                        FolderCard(name: name, mode: viewMode) { onOpenFolder(name) }
                            .contextMenu { folderContextMenu(name) }
                    }
                }
                ForEach(notes) { note in
                    NavigationLink(value: note.id) {
                        NotebookCard(note: note, mode: viewMode,
                                     onRename: onRenameNotebook.map { cb in { cb(note) } })
                    }
                }
            }
            .padding()
        }
    }

    @ViewBuilder
    private var listContent: some View {
        List {
            if showFolders && !folders.isEmpty {
                Section(String(localized: "文件夹")) {
                    ForEach(folders, id: \.self) { name in
                        FolderRow(name: name) { onOpenFolder(name) }
                            .contextMenu { folderContextMenu(name) }
                    }
                }
            }
            Section {
                ForEach(notes) { note in
                    NavigationLink(value: note.id) {
                        NotebookRow(note: note, onRename: onRenameNotebook.map { cb in { cb(note) } })
                    }
                }
            } header: {
                if showFolders {
                    Text(String(localized: "笔记"))
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    @ViewBuilder
    private func folderContextMenu(_ name: String) -> some View {
        if let onRename = onRenameFolder {
            Button { onRename(name) } label: {
                Label(String(localized: "重命名"), systemImage: "pencil")
            }
        }
        if let onDelete = onDeleteFolder {
            Button(role: .destructive) { onDelete(name) } label: {
                Label(String(localized: "删除文件夹"), systemImage: "folder.badge.minus")
            }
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
            if let onNewNotebook {
                Button(String(localized: "新建笔记本"), action: onNewNotebook)
                    .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}

/// 文件夹卡片（网格）。
private struct FolderCard: View {
    let name: String
    let mode: Int
    let action: () -> Void
    @EnvironmentObject var library: LibraryStore

    private var count: Int { library.activeNotebooks.filter { $0.folder == name }.count }
    private var iconSize: CGFloat { mode == 0 ? 56 : (mode == 2 ? 24 : 40) }
    private var coverHeight: CGFloat { mode == 0 ? 180 : (mode == 2 ? 84 : 130) }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.orange.opacity(0.18))
                    Image(systemName: "folder.fill")
                        .font(.system(size: iconSize))
                        .foregroundStyle(.orange)
                }
                .frame(height: coverHeight)
                Text(name)
                    .font(mode == 2 ? .caption.weight(.medium) : .subheadline.weight(.medium))
                    .lineLimit(1)
                    .foregroundStyle(.primary)
                if mode != 2 {
                    Text(String(format: String(localized: "%d 本笔记"), count))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

/// 文件夹列表行。
private struct FolderRow: View {
    let name: String
    let action: () -> Void
    @EnvironmentObject var library: LibraryStore

    private var count: Int { library.activeNotebooks.filter { $0.folder == name }.count }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "folder.fill")
                    .font(.title3)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.subheadline.weight(.medium)).lineLimit(1)
                    Text(String(format: String(localized: "%d 本笔记"), count))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 笔记本卡片（图标视图）。
private struct NotebookCard: View {
    let note: Notebook
    let mode: Int
    var onRename: (() -> Void)? = nil
    @EnvironmentObject var library: LibraryStore
    @State private var exportURL: URL?
    @State private var exportError: String?
    @State private var isExporting = false

    private var coverHeight: CGFloat { mode == 0 ? 180 : (mode == 2 ? 84 : 130) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CoverTemplateView(cover: note.coverTemplate, palette: note.coverPalette,
                              title: mode == 2 ? "" : note.title, showsTitle: mode != 2)
                .aspectRatio(3 / 4, contentMode: .fill)
                .frame(height: coverHeight)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.gray.opacity(0.25), lineWidth: 0.8)
                )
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
        .sheet(isPresented: Binding(
            get: { self.exportURL != nil },
            set: { if !$0 { self.exportURL = nil } }
        )) {
            if let url = self.exportURL {
                ActivityView(items: [url]) { self.exportURL = nil }
            }
        }
        .alert(String(localized: "导出 PDF"), isPresented: Binding(
            get: { self.exportError != nil },
            set: { if !$0 { self.exportError = nil } }
        )) {
            Button(String(localized: "好"), role: .cancel) {}
        } message: {
            Text(self.exportError ?? "")
        }
    }

    /// 从书架直接导出整本 PDF（与编辑器内「导出 PDF」同一合成管线）。
    private func exportPDF() {
        guard !self.isExporting else { return }
        let nb = self.note
        guard !nb.pages.isEmpty else {
            self.exportError = String(localized: "笔记本没有可导出的页面")
            return
        }
        self.isExporting = true
        let dir = self.library.directory(for: nb.id)
        let ink = InkStore(directory: dir)
        let docs = DocumentStore(directory: dir)
        let texts = TextStore(directory: dir)
        let imgs = ImageAnnotationStore(directory: dir)
        DispatchQueue.global(qos: .userInitiated).async {
            let result: Result<URL, Error>
            do {
                result = .success(try NotebookExporter.export(
                    notebook: nb, inkStore: ink, documentStore: docs,
                    textStore: texts, imageStore: imgs))
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async {
                self.isExporting = false
                switch result {
                case .success(let url):
                    self.exportURL = url
                case .failure(let err):
                    self.exportError = (err as? LocalizedError)?.errorDescription
                        ?? String(localized: "导出失败")
                }
            }
        }
    }

    @ViewBuilder
    private var cardMenu: some View {
        Button { self.exportPDF() } label: {
            Label(String(localized: "导出 PDF"), systemImage: "square.and.arrow.up")
        }
        .disabled(self.isExporting)
        if let onRename {
            Button { onRename() } label: {
                Label(String(localized: "重命名"), systemImage: "pencil")
            }
        }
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
    var onRename: (() -> Void)? = nil
    @EnvironmentObject var library: LibraryStore
    @State private var exportURL: URL?
    @State private var exportError: String?
    @State private var isExporting = false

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
        .sheet(isPresented: Binding(
            get: { self.exportURL != nil },
            set: { if !$0 { self.exportURL = nil } }
        )) {
            if let url = self.exportURL {
                ActivityView(items: [url]) { self.exportURL = nil }
            }
        }
        .alert(String(localized: "导出 PDF"), isPresented: Binding(
            get: { self.exportError != nil },
            set: { if !$0 { self.exportError = nil } }
        )) {
            Button(String(localized: "好"), role: .cancel) {}
        } message: {
            Text(self.exportError ?? "")
        }
    }

    /// 从书架直接导出整本 PDF（与编辑器内「导出 PDF」同一合成管线）。
    private func exportPDF() {
        guard !self.isExporting else { return }
        let nb = self.note
        guard !nb.pages.isEmpty else {
            self.exportError = String(localized: "笔记本没有可导出的页面")
            return
        }
        self.isExporting = true
        let dir = self.library.directory(for: nb.id)
        let ink = InkStore(directory: dir)
        let docs = DocumentStore(directory: dir)
        let texts = TextStore(directory: dir)
        let imgs = ImageAnnotationStore(directory: dir)
        DispatchQueue.global(qos: .userInitiated).async {
            let result: Result<URL, Error>
            do {
                result = .success(try NotebookExporter.export(
                    notebook: nb, inkStore: ink, documentStore: docs,
                    textStore: texts, imageStore: imgs))
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async {
                self.isExporting = false
                switch result {
                case .success(let url):
                    self.exportURL = url
                case .failure(let err):
                    self.exportError = (err as? LocalizedError)?.errorDescription
                        ?? String(localized: "导出失败")
                }
            }
        }
    }

    @ViewBuilder
    private var rowMenu: some View {
        Button { self.exportPDF() } label: {
            Label(String(localized: "导出 PDF"), systemImage: "square.and.arrow.up")
        }
        .disabled(self.isExporting)
        if let onRename {
            Button { onRename() } label: {
                Label(String(localized: "重命名"), systemImage: "pencil")
            }
        }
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
    @State private var folder: String

    // 模板选择：默认取内置第一套（经典学习）。
    @State private var selectedTemplate: NotebookTemplate = NotebookTemplate.builtins[0]
    @State private var showingTemplateGallery = false
    // 版式：纸张尺寸 + 网格/横格间距（选中模板时同步默认值）。
    @State private var paperSize: PaperSize = .a4
    @State private var gridSpacing: Double = 40
    @State private var lineSpacing: Double = 44

    init(initialFolder: String = "") {
        _folder = State(initialValue: initialFolder)
    }

    private func applyTemplateDefaults(_ tpl: NotebookTemplate) {
        selectedTemplate = tpl
        paperSize = tpl.paper
        gridSpacing = Double(tpl.gridSpacing)
        lineSpacing = Double(tpl.lineSpacing)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(String(localized: "名称")) {
                    TextField(String(localized: "笔记本名称"), text: $title)
                }

                Section(String(localized: "模板")) {
                    Button {
                        showingTemplateGallery = true
                    } label: {
                        HStack(spacing: 12) {
                            CoverTemplateView(cover: selectedTemplate.cover,
                                              palette: selectedTemplate.palette,
                                              title: "", showsTitle: false)
                                .frame(width: 40, height: 54)
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(selectedTemplate.name)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text("\(selectedTemplate.coverStyle.displayName) · \(selectedTemplate.pageStyle.displayName)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Section(String(localized: "版式与间距")) {
                    Picker(String(localized: "纸张尺寸"), selection: $paperSize) {
                        ForEach(PaperSize.allCases) { size in
                            Text(size.displayName).tag(size)
                        }
                    }
                    HStack {
                        Text(String(localized: "方格/点阵")).font(.caption).foregroundStyle(.secondary)
                        Slider(value: $gridSpacing, in: 16...80, step: 2)
                        Text("\(Int(gridSpacing))").monospacedDigit().frame(width: 32)
                    }
                    HStack {
                        Text(String(localized: "横格/行距")).font(.caption).foregroundStyle(.secondary)
                        Slider(value: $lineSpacing, in: 20...100, step: 2)
                        Text("\(Int(lineSpacing))").monospacedDigit().frame(width: 32)
                    }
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
                        _ = library.createNotebook(
                            title: title,
                            cover: selectedTemplate.coverStyle,
                            palette: selectedTemplate.coverPalette,
                            page: selectedTemplate.pageStyle,
                            paperSize: paperSize,
                            gridSpacing: Int(gridSpacing),
                            lineSpacing: Int(lineSpacing),
                            folder: folder.isEmpty ? nil : folder
                        )
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $showingTemplateGallery) {
                TemplateGalleryView { chosen in
                    self.applyTemplateDefaults(chosen)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
