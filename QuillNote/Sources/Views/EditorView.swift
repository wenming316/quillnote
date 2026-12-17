import SwiftUI
import PencilKit
import PhotosUI

/// 笔记本编辑器：纸型背景 + PencilKit 画布 + 手写工具栏，支持多页与自动保存。
struct EditorView: View {
    let notebookID: UUID
    @EnvironmentObject var library: LibraryStore

    /// 支持的文档扩展名（自行过滤）。
    static let supportedDocumentExts: [String] = ["pdf", "docx", "doc", "txt", "epub"]
    /// 支持的图片扩展名（从「文件」插入图片时的兜底路径）。
    static let supportedImageExts: [String] = ["jpg", "jpeg", "png", "heic", "gif", "tiff", "bmp"]

    @State private var currentPageIndex: Int = 0
    @State private var config = PenConfig()
    @State private var showPageList = false
    @State private var showTemplatePicker = false
    @State private var showTemplateGallery = false
    @State private var showLayoutSheet = false
    @State private var showDocumentImporter = false
    @State private var showImageImporter = false
    @State private var photoItem: PhotosPickerItem?
    @State private var editingImage: UIImage?
    @State private var importMessage: String?
    @State private var shareURL: URL?
    @State private var isExporting = false
    @State private var isImportingEpub = false
    @StateObject private var bridge = CanvasBridge()

    // 套索 / 图案签名库
    @State private var lassoActive = false
    @State private var lassoSelection: Set<Int> = []
    @State private var lassoClipboard: PKDrawing?
    @State private var showStickerLibrary = false
    @State private var notice: String?
    @StateObject private var stickerStore = StickerStore()

    // 左侧缩略栏（显示状态持久化，缩放复位令牌）
    @AppStorage("qn.thumbnailSidebar.visible") private var showThumbnails = true
    @State private var resetZoomToken: Int = 0

    // 缩略图缓存与书签跳转
    @StateObject private var thumbCache = ThumbnailCache()
    @State private var showBookmarkJump = false

    // 整页缩放同步：画布内部 zoom 的倍率与视觉原点，供背景/底图/文字层对齐。
    @State private var pageZoomScale: CGFloat = 1
    @State private var pageZoomOrigin: CGPoint = .zero

    // 文字层
    @State private var textMode = false
    @State private var editingText: TextAnnotation?
    @State private var pendingNewText: TextAnnotation?
    @StateObject private var textStore = TextStore(directory: .temporaryDirectory)
    @StateObject private var fontStore = FontStore()

    private var inkStore: InkStore {
        InkStore(directory: self.library.directory(for: self.notebookID))
    }

    private var documentStore: DocumentStore {
        DocumentStore(directory: self.library.directory(for: self.notebookID))
    }

    /// 以 library 为唯一数据源：加页/删页后自动同步，杜绝本地快照过期。
    private var notebook: Notebook? { self.library.notebook(with: self.notebookID) }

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
                // 统一「添加」入口：展开后是有中文文字的菜单，避免图标拥挤/认不出。
                Menu {
                    Button { self.showDocumentImporter = true } label: {
                        Label(String(localized: "导入文档"), systemImage: "doc.badge.plus")
                    }
                    Button { self.showImageImporter = true } label: {
                        Label(String(localized: "插入图片"), systemImage: "photo")
                    }
                    Button { self.showStickerLibrary = true } label: {
                        Label(String(localized: "图案与签名"), systemImage: "star.square")
                    }
                    Button { self.addText() } label: {
                        Label(String(localized: "添加文字"), systemImage: "text.bubble")
                    }
                    Divider()
                    Button { self.exportPDF() } label: {
                        Label(String(localized: "导出 PDF"), systemImage: "square.and.arrow.up")
                    }
                } label: {
                    Image(systemName: "plus.circle.fill")
                }
                .accessibilityLabel(String(localized: "添加"))

                // 缩放复位：把整页缩放回 1x。
                Button { self.resetZoomToken += 1 } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                .accessibilityLabel(String(localized: "复位缩放"))

                // 缩略栏显示/隐藏。
                Button { self.showThumbnails.toggle() } label: {
                    Image(systemName: self.showThumbnails ? "sidebar.left" : "sidebar.left")
                        .foregroundStyle(self.showThumbnails ? Color.accentColor : Color.primary)
                }
                .accessibilityLabel(String(localized: "缩略栏"))

                // 当前页书签切换。
                Button { self.toggleBookmarkCurrent() } label: {
                    Image(systemName: (self.currentPage?.isBookmarked ?? false) ? "bookmark.fill" : "bookmark")
                        .foregroundStyle((self.currentPage?.isBookmarked ?? false) ? Color.accentColor : Color.primary)
                }
                .accessibilityLabel(String(localized: "书签"))

                Button { self.toggleLasso() } label: {
                    Image(systemName: self.lassoActive ? "lasso.brightblend" : "lasso")
                        .foregroundStyle(self.lassoActive ? Color.accentColor : Color.primary)
                }
                .accessibilityLabel(String(localized: "套索"))

                Menu {
                    Button { self.showTemplatePicker = true } label: {
                        Label(String(localized: "更换正文纸型"), systemImage: "grid")
                    }
                    Button { self.showLayoutSheet = true } label: {
                        Label(String(localized: "版式与间距"), systemImage: "ruler")
                    }
                    Button { self.showTemplateGallery = true } label: {
                        Label(String(localized: "套用整套模板"), systemImage: "paintbrush.fill")
                    }
                } label: {
                    Image(systemName: "grid")
                }
                .accessibilityLabel(String(localized: "模板"))

                Button { self.toggleTextMode() } label: {
                    Image(systemName: self.textMode ? "text.bubble.fill" : "text.bubble")
                        .foregroundStyle(self.textMode ? Color.accentColor : Color.primary)
                }
                .accessibilityLabel(String(localized: "文字"))

                Button { self.showPageList = true } label: {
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
        .sheet(isPresented: self.$showTemplateGallery) {
            TemplateGalleryView { chosen in
                self.applyTemplate(chosen)
            }
        }
        .sheet(item: self.$editingText) { item in
            TextEditorSheet(
                draft: item,
                isNew: false,
                onSave: { updated in self.textStore.update(updated) },
                onDelete: { id in self.textStore.remove(id: id) }
            )
            .environmentObject(self.fontStore)
        }
        .sheet(isPresented: .init(
            get: { self.pendingNewText != nil },
            set: { if !$0 { self.pendingNewText = nil } }
        )) {
            if let draft = self.pendingNewText {
                TextEditorSheet(
                    draft: draft,
                    isNew: true,
                    onSave: { newItem in self.textStore.add(newItem) },
                    onDelete: nil
                )
                .environmentObject(self.fontStore)
            }
        }
        .sheet(isPresented: self.$showLayoutSheet) {
            if let nb = self.notebook {
                LayoutSettingsSheet(notebook: nb) { paperSize, grid, line in
                    self.applyLayout(paperSize: paperSize, gridSpacing: grid, lineSpacing: line)
                }
            }
        }
        // 图案库 / 手写签名库。
        .sheet(isPresented: self.$showStickerLibrary) {
            StickerLibraryView { drawing, sourceSize in
                self.insertSticker(drawing, sourceSize: sourceSize)
            }
            .environmentObject(self.stickerStore)
        }
        .alert(String(localized: "提示"), isPresented: .init(
            get: { self.notice != nil },
            set: { if !$0 { self.notice = nil } }
        )) {
            Button(String(localized: "好"), role: .cancel) { self.notice = nil }
        } message: {
            Text(self.notice ?? "")
        }
        // 原生文档选择器：选出后系统已复制到沙盒临时目录，可直接读取。
        .sheet(isPresented: self.$showDocumentImporter) {
            DocumentPickerView(
                onPick: { url in self.handlePickedDocument(url: url) },
                onCancel: {}
            )
        }
        .photosPicker(
            isPresented: self.$showImageImporter,
            selection: self.$photoItem,
            matching: .images
        )
        .onChange(of: self.photoItem) { newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    await MainActor.run { self.editingImage = image }
                }
                await MainActor.run { self.photoItem = nil }
            }
        }
        // 图片编辑（缩放 / 拖动 / 裁剪）完成后再插入。
        .sheet(isPresented: .init(
            get: { self.editingImage != nil },
            set: { if !$0 { self.editingImage = nil } }
        )) {
            if let image = self.editingImage {
                ImageCropView(
                    image: image,
                    onConfirm: { cropped in
                        self.editingImage = nil
                        if let data = cropped.jpegData(compressionQuality: 0.92) {
                            self.insertImage(data: data)
                        }
                    },
                    onCancel: { self.editingImage = nil }
                )
            }
        }
        .alert(String(localized: "导入"), isPresented: .init(
            get: { self.importMessage != nil },
            set: { if !$0 { self.importMessage = nil } }
        )) {
            Button(String(localized: "好"), role: .cancel) { self.importMessage = nil }
        } message: {
            Text(self.importMessage ?? "")
        }
        // 导出进度遮罩。
        .overlay {
            if self.isExporting {
                ZStack {
                    Color.black.opacity(0.35).ignoresSafeArea()
                    VStack(spacing: 14) {
                        ProgressView()
                        Text(String(localized: "正在生成 PDF…"))
                            .font(.subheadline).foregroundStyle(.primary)
                    }
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
        // 系统分享导出的 PDF。
        .sheet(isPresented: .init(
            get: { self.shareURL != nil },
            set: { if !$0 { self.shareURL = nil } }
        )) {
            if let url = self.shareURL {
                ActivityView(items: [url]) { self.shareURL = nil }
            }
        }
        .onAppear {
            self.textStore.rebind(directory: self.library.directory(for: self.notebookID))
            self.load()
        }
    }

    @ViewBuilder
    private func editorContent(notebook nb: Notebook, page: Page) -> some View {
        // 在视图构建期（安全时机）把依赖解析为局部快照，供画布回调捕获。
        // 关键：这些回调会在 dismantleUIView（视图销毁期）触发，闭包绝不能捕获 self，
        // 否则会经 self.inkStore 访问 @EnvironmentObject、经 self.thumbCache 写 @Published，
        // 与 SwiftUI 销毁 AttributeGraph 时产生独占访问冲突而闪退。
        let ink = self.inkStore
        let cache = self.thumbCache
        let zoomScale = self.$pageZoomScale
        let zoomOrigin = self.$pageZoomOrigin
        HStack(spacing: 0) {
            // 左侧缩略栏：可隐藏，点按跳页，长按切换书签。
            if self.showThumbnails {
                ThumbnailSidebar(
                    notebook: nb,
                    currentIndex: self.$currentPageIndex,
                    cache: cache,
                    inkStore: ink,
                    documentStore: self.documentStore,
                    textStore: self.textStore,
                    onSelect: { idx in self.goPage(idx) },
                    onToggleBookmark: { id in self.toggleBookmark(id, in: nb) }
                )
                .frame(width: 96)
                .transition(.move(edge: .leading))
            }

            VStack(spacing: 0) {
                ZStack(alignment: .topLeading) {
                    // 空白页用纸型背景；文档/图片页渲染素材图。批注层不变，走同一套稳定逻辑。
                    // 背景层随画布一起缩放：套用与 UIKit zoomed view 完全相同的变换，
                    // 使纸型网格/底图与笔迹在任意缩放级别都精确对齐。
                    Group {
                        if page.kind == .blank {
                            PaperBackground(template: nb.pageTemplate,
                                            gridSpacing: CGFloat(nb.gridSpacing),
                                            lineSpacing: CGFloat(nb.lineSpacing),
                                            musicSpacing: CGFloat(nb.lineSpacing) / 4)
                        } else {
                            AssetPageBackground(page: page, store: self.documentStore)
                                .id(page.id)
                        }
                    }
                    .scaleEffect(zoomScale.wrappedValue, anchor: .topLeading)
                    .offset(x: zoomOrigin.wrappedValue.x, y: zoomOrigin.wrappedValue.y)
                    InkCanvasView(
                        pageID: page.id,
                        config: self.config,
                        bridge: self.bridge,
                        // 纯文件 IO 闭包：只捕获局部 ink 快照，绝不捕获 self。
                        // 该闭包会在视图销毁（返回/换页）时由 dismantleUIView 调用。
                        onSave: { drawing, pageID, size in
                            ink.save(drawing, pageID: pageID)
                            ink.saveCanvasSize(size, pageID: pageID)
                        },
                        load: { pageID in
                            ink.load(pageID: pageID)
                        },
                        // 缩略图失效只在编辑期（笔画变化）触发，销毁期绝不执行。
                        onInkChanged: { pageID in
                            cache.invalidate(pageID: pageID)
                        },
                        lassoActive: self.lassoActive,
                        onPageSwipe: { delta in
                            self.goPage(self.currentPageIndex + delta)
                        },
                        resetZoomToken: self.resetZoomToken,
                        // 缩放同步：只写局部 binding 快照，不捕获 self。
                        onZoom: { scale, origin in
                            zoomScale.wrappedValue = scale
                            zoomOrigin.wrappedValue = origin
                        }
                    )
                    // 换页强制销毁重建，确保加载的是新页笔迹、旧页在 dismantle 时落盘。
                    .id(page.id)

                    // 套索覆盖层：套索模式下接管手势与选中编辑。
                    if self.lassoActive {
                        LassoOverlay(
                            bridge: self.bridge,
                            selection: self.$lassoSelection,
                            clipboard: self.$lassoClipboard,
                            close: { self.lassoActive = false },
                            notify: { msg in self.notice = msg }
                        )
                        .id(page.id)
                    }

                    // 文字层：文字模式下叠加文字对象，可拖动/点按编辑。随画布一起缩放。
                    if self.textMode && !self.lassoActive {
                        TextOverlayView(
                            pageID: page.id,
                            store: self.textStore,
                            textMode: true,
                            onRequestEdit: { item in self.editingText = item }
                        )
                        .id(page.id)
                        .scaleEffect(zoomScale.wrappedValue, anchor: .topLeading)
                        .offset(x: zoomOrigin.wrappedValue.x, y: zoomOrigin.wrappedValue.y)
                    }
                }
                .clipped()

                Divider()
                InkToolbar(
                    config: self.$config,
                    canUndo: self.bridge.canUndo,
                    canRedo: self.bridge.canRedo,
                    onUndo: { self.bridge.undo() },
                    onRedo: { self.bridge.redo() },
                    onClear: { self.bridge.clear() }
                )
            }
        }
        .safeAreaInset(edge: .bottom) {
            self.pageNavigationBar(pageCount: nb.pages.count)
        }
        .sheet(isPresented: self.$showBookmarkJump) {
            if let nb = self.notebook {
                BookmarkJumpSheet(notebook: nb) { idx in self.goPage(idx) }
            }
        }
    }

    private func pageNavigationBar(pageCount: Int) -> some View {
        HStack(spacing: 16) {
            Button { self.goPage(self.currentPageIndex - 1) } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(self.currentPageIndex <= 0)

            Text("\(self.currentPageIndex + 1) / \(pageCount)")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)

            Button { self.goPage(self.currentPageIndex + 1) } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(self.currentPageIndex >= pageCount - 1)

            // 书签快速定位：列出所有已收藏页面，点按直达。
            Button { self.showBookmarkJump = true } label: {
                Image(systemName: "bookmark")
            }
            .disabled((self.notebook?.pages.filter { $0.isBookmarked }.isEmpty ?? true))

            Spacer()
            Text(AppVersion.display).font(.caption2).foregroundStyle(.tertiary)

            Button { self.addPage() } label: {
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
        guard let nb = self.notebook else { return }
        self.currentPageIndex = min(self.currentPageIndex, max(nb.pages.count - 1, 0))
    }

    private func goPage(_ index: Int) {
        guard let nb = self.notebook, index >= 0, index < nb.pages.count, index != self.currentPageIndex else { return }
        // 旧页画布会因 .id 变化触发 dismantleUIView 自动保存，这里只切索引。
        // 换页时复位缩放：新画布为 1x，背景层也要回到 1x/零偏移以免错位。
        self.pageZoomScale = 1
        self.pageZoomOrigin = .zero
        self.currentPageIndex = index
    }

    /// 切换当前页的书签状态。
    private func toggleBookmarkCurrent() {
        guard let nb = self.notebook, self.currentPageIndex < nb.pages.count else { return }
        self.toggleBookmark(nb.pages[self.currentPageIndex].id, in: nb)
    }

    /// 按稳定 page.id 切换某页书签，写回资料库。
    private func toggleBookmark(_ pageID: UUID, in nb: Notebook) {
        guard let idx = nb.pages.firstIndex(where: { $0.id == pageID }) else { return }
        var changed = nb
        changed.pages[idx].isBookmarked.toggle()
        self.library.update(changed)
    }

    private func addPage() {
        guard var nb = self.notebook else { return }
        let insertAt = self.currentPageIndex + 1
        let newPage = Page(kind: .blank)
        nb.pages.insert(newPage, at: insertAt)
        // 先切索引再持久化：只触发一次视图重建，避免中间态下画布被反复销毁/重建。
        self.currentPageIndex = insertAt
        self.library.update(nb)
    }

    private func changeTemplate(_ raw: String) {
        guard var nb = self.notebook else { return }
        nb.pageTemplate = raw
        self.library.update(nb)
        self.showTemplatePicker = false
    }

    /// 套用整套模板：一次性更新封面样式、配色与正文纸型（含版式间距）。
    private func applyTemplate(_ tpl: NotebookTemplate) {
        guard var nb = self.notebook else { return }
        nb.coverTemplate = tpl.cover
        nb.coverPalette = tpl.palette
        nb.pageTemplate = tpl.page
        nb.paperSize = tpl.paperSize
        nb.gridSpacing = tpl.gridSpacing
        nb.lineSpacing = tpl.lineSpacing
        self.library.update(nb)
        self.showTemplateGallery = false
        self.notice = String(format: String(localized: "已套用模板「%@」"), tpl.name)
    }

    /// 切换文字模式：与套索互斥，进入文字模式时退出套索。
    private func toggleTextMode() {
        self.textMode.toggle()
        if self.textMode {
            self.lassoActive = false
            self.lassoSelection = []
        }
    }

    /// 新建文字：在当前页中央放一个空文字对象草案，交给编辑面板。
    private func addText() {
        self.textMode = true
        self.lassoActive = false
        self.pendingNewText = TextAnnotation(pageID: self.currentPage?.id ?? UUID())
    }

    /// 应用版式设置（纸张尺寸 + 网格/横格间距）。
    private func applyLayout(paperSize: PaperSize, gridSpacing: Int, lineSpacing: Int) {
        guard var nb = self.notebook else { return }
        nb.paperSize = paperSize.rawValue
        nb.gridSpacing = gridSpacing
        nb.lineSpacing = lineSpacing
        self.library.update(nb)
        self.showLayoutSheet = false
        self.notice = String(localized: "版式已更新")
    }

    /// 切换套索模式：开启时清除选中、阻止翻页误触。
    private func toggleLasso() {
        self.lassoActive.toggle()
        if !self.lassoActive { self.lassoSelection = [] }
    }

    /// 插入图案 / 签名：按笔迹真实包围盒等比缩放并居中，合并进当前页笔迹。
    /// sourceSize 保留以兼容调用方，但不再作为缩放基准——签名笔迹坐标原点未必在 (0,0)，
    /// 用名义尺寸会导致过大且偏位。
    private func insertSticker(_ source: PKDrawing, sourceSize: CGFloat) {
        guard !source.strokes.isEmpty else { return }
        let base = self.bridge.liveDrawing
        let canvasSize = self.inkStore.canvasSize(for: self.currentPage?.id ?? UUID()) ?? CGSize(width: 800, height: 1100)

        // 用真实渲染包围盒定尺寸与中心（旧逻辑按 sourceSize=220 + 固定平移，签名会偏左且过大）。
        let box = source.bounds
        guard box.width > 1, box.height > 1 else { return }

        // 缩放到画布的 28%（此前 40% 偏大、易超出右边缘），宽高取较小倍率避免溢出。
        let maxW = canvasSize.width * 0.28
        let maxH = canvasSize.height * 0.28
        let factor = min(maxW / box.width, maxH / box.height)
        guard factor > 0 else { return }

        // 以笔迹中心缩放后整体平移到画布正中心。
        let srcCenter = CGPoint(x: box.midX, y: box.midY)
        let canvasCenter = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
        let t = LassoService.scaleTransform(factor: factor, around: srcCenter)
            .concatenating(CGAffineTransform(
                translationX: canvasCenter.x - srcCenter.x,
                y: canvasCenter.y - srcCenter.y
            ))
        let placed = LassoService.transform(source, indices: Set(0..<source.strokes.count), by: t)
        self.bridge.commitExternal(LassoService.append(base, placed))
        self.notice = String(localized: "已插入图案或签名，可用套索调整位置")
    }

    /// 导出整本为 PDF：后台合成，完成后弹出系统分享面板。
    private func exportPDF() {
        guard let nb = self.notebook, !nb.pages.isEmpty else {
            self.importMessage = String(localized: "笔记本没有可导出的页面")
            return
        }
        self.isExporting = true
        let ink = self.inkStore
        let docs = self.documentStore
        DispatchQueue.global(qos: .userInitiated).async {
            let result: Result<URL, Error>
            do {
                result = .success(try NotebookExporter.export(notebook: nb, inkStore: ink,
                                                              documentStore: docs,
                                                              textStore: self.textStore))
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async {
                self.isExporting = false
                switch result {
                case .success(let url):
                    self.shareURL = url
                case .failure(let err):
                    self.importMessage = (err as? LocalizedError)?.errorDescription
                        ?? String(localized: "导出失败")
                }
            }
        }
    }

    /// 在当前页之后插入导入的文档页（PDF 每页一张）。
    private func insertDocument(url: URL) {
        guard var nb = self.notebook else { return }
        do {
            let pages = try self.documentStore.importDocument(url: url)
            guard !pages.isEmpty else { return }
            let insertAt = self.currentPageIndex + 1
            nb.pages.insert(contentsOf: pages, at: insertAt)
            self.library.update(nb)
            // 跳到导入的第一页，用户可立即批注。
            self.currentPageIndex = insertAt
            self.importMessage = String(format: String(localized: "已导入 %d 页"), pages.count)
        } catch let err as LocalizedError {
            self.importMessage = err.errorDescription ?? String(localized: "导入失败")
        } catch {
            self.importMessage = String(localized: "导入失败")
        }
    }

    /// 导入 epub：WebKit 渲染分页后转为标准文档页，耗时较长，显示进度并防重复点击。
    private func insertEpub(url: URL) {
        guard !self.isImportingEpub, self.notebook != nil else { return }
        self.isImportingEpub = true
        self.importMessage = String(localized: "正在转换 epub，请稍候…")
        let store = self.documentStore
        Task {
            let result: Result<[Page], Error>
            do {
                let pages = try await store.importEpub(url: url)
                result = .success(pages)
            } catch {
                result = .failure(error)
            }
            await MainActor.run {
                self.isImportingEpub = false
                switch result {
                case .success(let pages):
                    guard !pages.isEmpty else {
                        self.importMessage = String(localized: "epub 未生成任何页面")
                        return
                    }
                    guard var fresh = self.notebook else { return }
                    let insertAt = min(self.currentPageIndex + 1, fresh.pages.count)
                    fresh.pages.insert(contentsOf: pages, at: insertAt)
                    self.library.update(fresh)
                    self.currentPageIndex = insertAt
                    self.importMessage = String(format: String(localized: "已导入 %d 页"), pages.count)
                case .failure(let err):
                    self.importMessage = (err as? LocalizedError)?.errorDescription
                        ?? String(localized: "epub 导入失败")
                }
            }
        }
    }

    /// 处理原生文档选择器选中的文件：文档直接导入，图片进入裁剪编辑。
    private func handlePickedDocument(url: URL) {
        let ext = url.pathExtension.lowercased()
        if ext == "epub" {
            self.insertEpub(url: url)
        } else if Self.supportedDocumentExts.contains(ext) {
            self.insertDocument(url: url)
        } else if Self.supportedImageExts.contains(ext) {
            // 从「文件」选了图片：读取后进入统一的裁剪编辑流程。
            if let data = try? Data(contentsOf: url), let image = UIImage(data: data) {
                self.editingImage = image
            } else {
                self.importMessage = String(localized: "图片无法读取")
            }
        } else {
            self.importMessage = String(
                format: String(localized: "暂不支持格式 %@"),
                ext.isEmpty ? "—" : ext
            )
        }
    }

    /// 在当前页之后插入相册图片页。
    private func insertImage(data: Data) {
        guard var nb = self.notebook else { return }
        do {
            let page = try self.documentStore.importImage(data: data)
            let insertAt = self.currentPageIndex + 1
            nb.pages.insert(page, at: insertAt)
            self.library.update(nb)
            self.currentPageIndex = insertAt
            self.importMessage = String(localized: "已插入图片")
        } catch let err as LocalizedError {
            self.importMessage = err.errorDescription ?? String(localized: "插入失败")
        } catch {
            self.importMessage = String(localized: "插入失败")
        }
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
                    ForEach(Array(nb.pages.enumerated()), id: \.element.id) { i, page in
                        HStack(spacing: 8) {
                            Button {
                                self.currentIndex = i
                                self.dismiss()
                            } label: {
                                HStack {
                                    Image(systemName: "doc.text")
                                    Text(String(localized: "第 \(i + 1) 页"))
                                    if i == self.currentIndex {
                                        Image(systemName: "checkmark").foregroundStyle(.tint)
                                    }
                                }
                            }
                            .buttonStyle(.plain)

                            Spacer()

                            // 书签切换。
                            Button {
                                self.toggleBookmark(id: page.id, in: nb)
                            } label: {
                                Image(systemName: page.isBookmarked ? "bookmark.fill" : "bookmark")
                                    .foregroundStyle(page.isBookmarked ? Color.accentColor : Color.secondary)
                            }
                            .buttonStyle(.plain)

                            // 明确的删除按钮：按稳定 page.id 删除，不依赖 List 的索引集合。
                            Button(role: .destructive) {
                                self.deletePage(id: page.id, in: nb)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.plain)
                        }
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

    /// 按稳定 id 切换单页书签。
    private func toggleBookmark(id: UUID, in nb: Notebook) {
        guard let idx = nb.pages.firstIndex(where: { $0.id == id }) else { return }
        var changed = nb
        changed.pages[idx].isBookmarked.toggle()
        self.library.update(changed)
    }

    /// 按稳定 id 删除单页，避免依赖 List 索引集合。
    private func deletePage(id: UUID, in nb: Notebook) {
        guard let removeIndex = nb.pages.firstIndex(where: { $0.id == id }) else { return }
        var changed = nb
        let store = InkStore(directory: self.library.directory(for: self.notebookID))
        store.remove(pageID: id)                       // 删除该页笔迹文件
        changed.pages.remove(at: removeIndex)
        if changed.pages.isEmpty { changed.pages = [Page(kind: .blank)] }

        // 调整当前页索引：删的是当前页或之前的页时，指向合理的一页。
        if self.currentIndex > removeIndex {
            self.currentIndex -= 1
        }
        self.currentIndex = min(max(self.currentIndex, 0), changed.pages.count - 1)

        self.library.update(changed)
    }
}

/// 纸型模板选项。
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
                Button {
                    self.onPick(item.raw)
                    self.dismiss()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.name).foregroundStyle(.primary)
                            PaperTemplatePreview(template: item.raw)
                                .frame(width: 60, height: 40)
                                .border(Color.gray.opacity(0.3))
                        }
                        if self.template == item.raw {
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

// MARK: - 左侧缩略栏 / 缩略图缓存 / 书签跳转

/// 页面缩略图缓存：后台异步生成，按 pageID 存储；笔迹变化时使单页失效。
private final class ThumbnailCache: ObservableObject {
    @Published private(set) var images: [UUID: UIImage] = [:]
    /// 正在生成中的页，避免重复任务。
    private var generating: Set<UUID> = []

    func image(for pageID: UUID) -> UIImage? { images[pageID] }

    /// 让某页缩略图失效（笔迹改动后调用），下次显示重新生成。
    func invalidate(pageID: UUID) {
        images.removeValue(forKey: pageID)
    }

    /// 确保某页缩略图存在；不存在则后台生成后回主线程发布。
    func ensure(page: Page, notebook: Notebook, inkStore: InkStore,
                documentStore: DocumentStore, textStore: TextStore?) {
        guard images[page.id] == nil, !generating.contains(page.id) else { return }
        generating.insert(page.id)
        // 捕获值快照，后台合成（UIKit 图像渲染可在后台线程）。
        DispatchQueue.global(qos: .userInitiated).async {
            let img = NotebookExporter.thumbnail(
                for: page, notebook: notebook, inkStore: inkStore,
                documentStore: documentStore, textStore: textStore
            )
            DispatchQueue.main.async {
                self.generating.remove(page.id)
                self.images[page.id] = img
            }
        }
    }
}

/// 左侧缩略栏：纵向滚动显示每页缩略图，点按跳页、长按切换书签，当前页高亮。
private struct ThumbnailSidebar: View {
    let notebook: Notebook
    @Binding var currentIndex: Int
    @ObservedObject var cache: ThumbnailCache
    let inkStore: InkStore
    let documentStore: DocumentStore
    let textStore: TextStore?
    let onSelect: (Int) -> Void
    let onToggleBookmark: (UUID) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(Array(notebook.pages.enumerated()), id: \.element.id) { i, page in
                    let isCurrent = i == self.currentIndex
                    VStack(spacing: 4) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.white)
                                .shadow(radius: 1)
                            if let img = self.cache.image(for: page.id) {
                                Image(uiImage: img)
                                    .resizable()
                                    .scaledToFit()
                                    .padding(2)
                            } else {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                        .frame(width: 78, height: 104)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(isCurrent ? Color.accentColor : Color.clear, lineWidth: 2.5)
                        )
                        .overlay(alignment: .topTrailing) {
                            if page.isBookmarked {
                                Image(systemName: "bookmark.fill")
                                    .font(.caption)
                                    .foregroundStyle(Color.accentColor)
                                    .padding(3)
                            }
                        }
                        Text("\(i + 1)")
                            .font(.caption2)
                            .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { self.onSelect(i) }
                    .onLongPressGesture { self.onToggleBookmark(page.id) }
                    .onAppear {
                        self.cache.ensure(page: page, notebook: notebook,
                                          inkStore: self.inkStore,
                                          documentStore: self.documentStore,
                                          textStore: self.textStore)
                    }
                }
            }
            .padding(.vertical, 10)
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }
}

/// 书签快速跳转面板：列出所有已收藏页面，点按直达。
private struct BookmarkJumpSheet: View {
    let notebook: Notebook
    let onPick: (Int) -> Void
    @Environment(\.dismiss) private var dismiss

    private var bookmarked: [(Int, Page)] {
        notebook.pages.enumerated().filter { $0.element.isBookmarked }
    }

    var body: some View {
        NavigationStack {
            List {
                if bookmarked.isEmpty {
                    Text(String(localized: "还没有书签，长按缩略页或点顶部书签按钮添加"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(bookmarked, id: \.1.id) { pair in
                    let idx = pair.0
                    let page = pair.1
                    Button {
                        self.onPick(idx)
                        self.dismiss()
                    } label: {
                        HStack {
                            Image(systemName: "bookmark.fill")
                                .foregroundStyle(Color.accentColor)
                            Text(String(localized: "第 \(idx + 1) 页"))
                            if let f = page.sourceFile, (page.kind == .document || page.kind == .image) {
                                Text((f as NSString).lastPathComponent)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle(String(localized: "书签"))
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
