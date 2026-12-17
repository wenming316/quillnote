import SwiftUI
import PencilKit

/// 笔记本编辑器：纸型背景 + PencilKit 画布 + 手写工具栏，支持多页与自动保存。
struct EditorView: View {
    let notebookID: UUID
    @EnvironmentObject var library: LibraryStore

    @State private var notebook: Notebook?
    @State private var currentPageIndex: Int = 0
    @State private var drawing: PKDrawing = PKDrawing()
    @State private var config = PenConfig()
    @State private var showPageList = false
    @State private var showTemplatePicker = false

    // 撤销/重做：轻量快照栈（PKDrawing 值类型，复制安全）。
    @State private var undoStack: [PKDrawing] = []
    @State private var redoStack: [PKDrawing] = []

    private var inkStore: InkStore {
        InkStore(directory: self.library.directory(for: self.notebookID))
    }

    private var currentPage: Page? {
        guard let nb = self.notebook, self.currentPageIndex < nb.pages.count else { return nil }
        return nb.pages[self.currentPageIndex]
    }

    var body: some View {
        Group {
            if let nb = self.notebook, let page = self.currentPage {
                self.editorContent(notebook: nb, page: page)
            } else {
                ProgressView()
            }
        }
        .navigationTitle(self.notebook?.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    self.showTemplatePicker = true
                } label: {
                    Image(systemName: "grid")
                }
                .accessibilityLabel(String(localized: "纸型"))

                Button {
                    self.showPageList = true
                } label: {
                    Image(systemName: "rectangle.stack")
                }
                .accessibilityLabel(String(localized: "页面"))
            }
        }
        .sheet(isPresented: self.$showPageList) {
            PageListView(notebookID: self.notebookID, currentIndex: self.$currentPageIndex)
                .environmentObject(self.library)
        }
        .sheet(isPresented: self.$showTemplatePicker) {
            if let nb = self.notebook {
                TemplatePickerView(template: nb.pageTemplate) { chosen in
                    self.changeTemplate(chosen)
                }
            }
        }
        .onAppear { self.load() }
        .onDisappear { self.flushSave() }
    }

    @ViewBuilder
    private func editorContent(notebook nb: Notebook, page: Page) -> some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                PaperBackground(template: nb.pageTemplate)
                InkCanvasView(drawing: self.$drawing, config: self.config) { newDrawing in
                    self.pushUndo(before: self.drawing)
                    self.redoStack.removeAll()
                    self.inkStore.save(newDrawing, pageID: page.id)
                }
            }
            .clipped()

            Divider()
            InkToolbar(
                config: self.$config,
                canUndo: !self.undoStack.isEmpty,
                canRedo: !self.redoStack.isEmpty,
                onUndo: { self.undo() },
                onRedo: { self.redo() },
                onClear: { self.clearPage() }
            )
        }
        .safeAreaInset(edge: .bottom) {
            self.pageNavigationBar(pageCount: nb.pages.count)
        }
    }

    private func pageNavigationBar(pageCount: Int) -> some View {
        HStack(spacing: 16) {
            Button {
                self.goPage(self.currentPageIndex - 1)
            } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(self.currentPageIndex <= 0)

            Text("\(self.currentPageIndex + 1) / \(pageCount)")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)

            Button {
                self.goPage(self.currentPageIndex + 1)
            } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(self.currentPageIndex >= pageCount - 1)

            Spacer()

            Button {
                self.addPage()
            } label: {
                Label(String(localized: "加页"), systemImage: "plus")
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.regularMaterial)
    }

    // MARK: - 数据

    private func load() {
        guard let nb = self.library.notebook(with: self.notebookID) else { return }
        self.notebook = nb
        self.currentPageIndex = min(self.currentPageIndex, max(nb.pages.count - 1, 0))
        self.loadPage()
    }

    private func loadPage() {
        guard let page = self.currentPage else {
            self.drawing = PKDrawing()
            return
        }
        self.drawing = self.inkStore.load(pageID: page.id)
        self.undoStack.removeAll()
        self.redoStack.removeAll()
    }

    private func goPage(_ index: Int) {
        guard let nb = self.notebook, index >= 0, index < nb.pages.count, index != self.currentPageIndex else { return }
        self.flushSave()
        self.currentPageIndex = index
        self.loadPage()
    }

    private func flushSave() {
        guard let page = self.currentPage else { return }
        self.inkStore.save(self.drawing, pageID: page.id)
    }

    private func addPage() {
        guard var nb = self.notebook else { return }
        let newPage = Page(kind: .blank)
        nb.pages.insert(newPage, at: self.currentPageIndex + 1)
        self.library.update(nb)
        self.notebook = nb
        self.currentPageIndex += 1
        self.loadPage()
    }

    private func changeTemplate(_ raw: String) {
        guard var nb = self.notebook else { return }
        nb.pageTemplate = raw
        self.library.update(nb)
        self.notebook = nb
        self.showTemplatePicker = false
    }

    // MARK: - 撤销/重做/清空

    private func pushUndo(before old: PKDrawing) {
        self.undoStack.append(old)
        if self.undoStack.count > 30 { self.undoStack.removeFirst() }
    }

    private func undo() {
        guard let previous = self.undoStack.popLast(), let page = self.currentPage else { return }
        self.redoStack.append(self.drawing)
        self.drawing = previous
        self.inkStore.save(previous, pageID: page.id)
    }

    private func redo() {
        guard let next = self.redoStack.popLast(), let page = self.currentPage else { return }
        self.undoStack.append(self.drawing)
        self.drawing = next
        self.inkStore.save(next, pageID: page.id)
    }

    private func clearPage() {
        guard let page = self.currentPage else { return }
        self.pushUndo(before: self.drawing)
        self.redoStack.removeAll()
        self.drawing = PKDrawing()
        self.inkStore.save(self.drawing, pageID: page.id)
    }
}

/// 页面列表：跳转、删除页。
private struct PageListView: View {
    let notebookID: UUID
    @Binding var currentIndex: Int
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    private var notebook: Notebook? { self.library.notebook(with: self.notebookID) }

    var body: some View {
        NavigationStack {
            List {
                if let nb = self.notebook {
                    ForEach(nb.pages.indices, id: \.self) { i in
                        Button {
                            self.currentIndex = i
                            self.dismiss()
                        } label: {
                            HStack {
                                Image(systemName: "doc.text")
                                Text(String(localized: "第 \(i + 1) 页"))
                                if i == self.currentIndex {
                                    Spacer()
                                    Image(systemName: "checkmark").foregroundStyle(.tint)
                                }
                            }
                        }
                    }
                    .onDelete { indexSet in
                        self.deletePages(at: indexSet, in: nb)
                    }
                }
            }
            .navigationTitle(String(localized: "页面"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "完成")) { self.dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func deletePages(at indexSet: IndexSet, in nb: Notebook) {
        var changed = nb
        let store = InkStore(directory: self.library.directory(for: self.notebookID))
        let ids = indexSet.compactMap { nb.pages.indices.contains($0) ? nb.pages[$0].id : nil }
        for id in ids { store.remove(pageID: id) }
        changed.pages.remove(atOffsets: indexSet)
        if changed.pages.isEmpty { changed.pages = [Page(kind: .blank)] }
        self.currentIndex = min(self.currentIndex, changed.pages.count - 1)
        self.library.update(changed)
    }
}

/// 纸型模板选项（Identifiable）。
private struct TemplateOption: Identifiable {
    let raw: String
    let name: String
    var id: String { raw }
}

/// 纸型模板选择器。
private struct TemplatePickerView: View {
    @State var template: String
    let onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    private let templates: [TemplateOption] = [
        TemplateOption(raw: "blank", name: String(localized: "空白")),
        TemplateOption(raw: "lined", name: String(localized: "横线")),
        TemplateOption(raw: "grid", name: String(localized: "方格")),
        TemplateOption(raw: "dots", name: String(localized: "点阵")),
        TemplateOption(raw: "music", name: String(localized: "五线谱")),
        TemplateOption(raw: "agenda", name: String(localized: "日程"))
    ]

    var body: some View {
        NavigationStack {
            List(self.templates) { item in
                let raw = item.raw
                let name = item.name
                Button {
                    self.onPick(raw)
                    self.dismiss()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(name).foregroundStyle(.primary)
                            PaperTemplatePreview(template: raw)
                                .frame(width: 60, height: 40)
                                .border(Color.gray.opacity(0.3))
                        }
                        if self.template == raw {
                            Spacer()
                            Image(systemName: "checkmark").foregroundStyle(.tint)
                        }
                    }
                }
            }
            .navigationTitle(String(localized: "正文纸型"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "完成")) { self.dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

/// 纸型小预览。
private struct PaperTemplatePreview: View {
    let template: String
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width; let h = geo.size.height
            Path { path in
                switch self.template {
                case "lined":
                    var y: CGFloat = 10
                    while y < h { path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: w, y: y)); y += 10 }
                case "grid":
                    var x: CGFloat = 0
                    while x <= w { path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: h)); x += 10 }
                    var y: CGFloat = 0
                    while y <= h { path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: w, y: y)); y += 10 }
                case "dots":
                    var y: CGFloat = 8
                    while y < h {
                        var x: CGFloat = 8
                        while x < w { path.addEllipse(in: CGRect(x: x, y: y, width: 1.5, height: 1.5)); x += 10 }
                        y += 10
                    }
                case "music":
                    for i in 0..<5 { let y = CGFloat(i) * 6 + 6; path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: w, y: y)) }
                case "agenda":
                    var y: CGFloat = 12
                    while y < h { path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: w, y: y)); y += 12 }
                default: break
                }
            }
            .stroke(Color.gray.opacity(0.5), lineWidth: 0.8)
        }
    }
}
