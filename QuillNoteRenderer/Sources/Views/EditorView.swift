import SwiftUI
import PencilKit
import PhotosUI
import UIKit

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
    /// 画笔模式：true 用系统原生 PKToolPicker（原笔迹效果），false 用自研 InkToolbar（含手形/粗细滑块等定制）。
    /// 持久化用户选择，跨会话保留。
    @AppStorage("qn.systemInkMode") private var systemInkMode = false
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
    @State private var isFlattening = false
    @State private var isImportingEpub = false
    @StateObject private var bridge = CanvasBridge()

    // 套索 / 图案签名库
    @State private var lassoActive = false
    @State private var lassoSelection: Set<Int> = []
    @State private var lassoClipboard: PKDrawing?
    @State private var showStickerLibrary = false
    @State private var notice: String?
    @StateObject private var stickerStore = StickerStore()

    // 左侧缩略栏（显示状态持久化，缩放复位令牌 + 多选编辑）
    @AppStorage("qn.thumbnailSidebar.visible") private var showThumbnails = true
    @State private var resetZoomToken: Int = 0
    @State private var thumbEditMode = false
    @State private var thumbSelection: Set<UUID> = []
    @ObservedObject private var pageClipboard = PageClipboard.shared

    // 缩略图缓存与书签跳转
    @StateObject private var thumbCache = ThumbnailCache()
    @State private var showBookmarkJump = false
    @State private var showVersionHistory = false

    // 浮动图片对象层：点选后裁剪/缩放/旋转/移动
    @StateObject private var imageStore = ImageAnnotationStore(directory: .temporaryDirectory)
    @State private var imageMode = false
    @State private var selectedImageID: UUID?
    @State private var cropTarget: ImageAnnotation?
    @State private var cropSourceImage: UIImage?

    // 整页缩放同步：自绘视口的绝对缩放倍率与页面左上角在视口坐标，供文字/图片/套索层对齐。
    @State private var pageZoomScale: CGFloat = 1
    @State private var pageZoomOrigin: CGPoint = .zero
    // 文档底图：按缩放档位异步加载；bgLoadedPageKey 保证只显示当前页的图（不串页）。
    @State private var bgLevel: Int = 1
    // 页面宽高比缓存：文档页比例来自 PDF mediaBox，不能在每次 body 求值时重复同步解析整本 PDF。
    @State private var pageAspects: [UUID: CGFloat] = [:]
    @State private var pageBackgroundImage: UIImage?
    @State private var bgLoadedPageKey: String = ""
    @State private var bgRequestKey: String = ""
    /// 已加载底图对应的渲染像素宽度（用于跳过同尺寸的重复渲染）。
    @State private var bgLoadedPixelWidth: CGFloat = 0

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
            if self.isExporting || self.isFlattening {
                ZStack {
                    Color.black.opacity(0.35).ignoresSafeArea()
                    VStack(spacing: 14) {
                        ProgressView()
                        Text(self.isFlattening ? String(localized: "正在固化标注…")
                                               : String(localized: "正在生成 PDF…"))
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
        // 对已插入的浮动图片再次裁剪：裁剪后替换素材文件并更新尺寸比例。
        .sheet(isPresented: .init(
            get: { self.cropSourceImage != nil },
            set: { if !$0 { self.cropSourceImage = nil; self.cropTarget = nil } }
        )) {
            if let src = self.cropSourceImage {
                ImageCropView(
                    image: src,
                    onConfirm: { cropped in
                        let store = self.imageStore
                        if let target = self.cropTarget,
                           let data = cropped.pngData(),
                           let rel = store.saveImageData(data, ext: "png") {
                            var changed = target
                            let old = changed.assetFile
                            changed.assetFile = rel
                            changed.aspect = Double(cropped.size.height / max(1, cropped.size.width))
                            store.update(changed)
                            store.removeAsset(relPath: old)
                            self.thumbCache.invalidate(pageID: changed.pageID)
                        }
                        self.cropSourceImage = nil
                        self.cropTarget = nil
                    },
                    onCancel: {
                        self.cropSourceImage = nil
                        self.cropTarget = nil
                    }
                )
            }
        }
        .onAppear {
            let dir = self.library.directory(for: self.notebookID)
            self.textStore.rebind(directory: dir)
            self.imageStore.rebind(directory: dir)
            // v3.28：注入整页快照恢复闭包，供撤销/重做「固化」时还原 page + ink/text/image。
            self.bridge.restorePageSnapshot = { snap in
                self.restorePageContentSnapshot(snap)
            }
            self.load()
        }
    }

    /// 顶部工具条：单行横向可滚动。窄屏 iPhone 左右滑动访问全部工具，
    /// 宽屏 iPad 一次显示全部；不再用双行布局，避免占用过多纵向空间或被截断。
    /// 用 safeAreaInset(edge: .top) 贴在导航栏下方。
    @ViewBuilder
    private func topToolStrip() -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                // 固化：把标注烘焙进底图（新旧图层合并），跨终端备份恢复后标注与原文一体化。
                self.toolButton(icon: "square.and.arrow.down.fill",
                                label: String(localized: "固化"), prominent: true) {
                    self.flattenCurrentPage()
                }

                // 添加：导入文档 / 插入图片 / 图案签名 / 文字 / 导出 PDF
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
                    self.toolChip(icon: "plus.circle.fill", label: String(localized: "添加"))
                }

                self.toolButton(icon: "arrow.up.left.and.arrow.down.right",
                                label: String(localized: "复位缩放")) {
                    self.resetZoomToken += 1
                }

                // 画笔模式切换：系统原生笔（原笔迹效果） ↔ 经典自研工具栏（手形/粗细滑块等）。
                self.toolButton(icon: self.systemInkMode ? "paintbrush.fill" : "pencil.circle",
                                label: self.systemInkMode ? String(localized: "系统笔")
                                                          : String(localized: "经典笔"),
                                active: self.systemInkMode) {
                    self.systemInkMode.toggle()
                }
                // 系统画笔模式下底部自研工具栏隐藏，这里补回撤销/重做/清空。
                if self.systemInkMode {
                    self.toolButton(icon: "arrow.uturn.backward", label: String(localized: "撤销")) {
                        self.bridge.undo()
                    }
                    self.toolButton(icon: "arrow.uturn.forward", label: String(localized: "重做")) {
                        self.bridge.redo()
                    }
                    self.toolButton(icon: "trash", label: String(localized: "清空")) {
                        self.bridge.clear()
                    }
                }

                self.toolButton(icon: "sidebar.left", label: String(localized: "缩略栏"),
                                active: self.showThumbnails) {
                    self.showThumbnails.toggle()
                }

                self.toolButton(icon: (self.currentPage?.isBookmarked ?? false) ? "bookmark.fill" : "bookmark",
                                label: String(localized: "书签"),
                                active: (self.currentPage?.isBookmarked ?? false)) {
                    self.toggleBookmarkCurrent()
                }

                self.toolButton(icon: self.lassoActive ? "lasso.brightblend" : "lasso",
                                label: String(localized: "套索"), active: self.lassoActive) {
                    self.toggleLasso()
                }

                // 模板：正文纸型 / 版式间距 / 整套模板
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
                    self.toolChip(icon: "grid", label: String(localized: "模板"))
                }

                self.toolButton(icon: self.textMode ? "text.bubble.fill" : "text.bubble",
                                label: String(localized: "文字"), active: self.textMode) {
                    self.toggleTextMode()
                }

                self.toolButton(icon: "photo.on.rectangle", label: String(localized: "整理图片"),
                                active: self.imageMode) {
                    self.toggleImageMode()
                }

                self.toolButton(icon: "rectangle.stack", label: String(localized: "页面")) {
                    self.showPageList = true
                }
            }
            .padding(.horizontal, 6)
        }
        .padding(.vertical, 4)
        .background(.regularMaterial)
    }

    private func toolButton(icon: String, label: String, active: Bool = false,
                            prominent: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button { action() } label: {
            self.toolChip(icon: icon, label: label, active: active, prominent: prominent)
        }
    }

    private func toolChip(icon: String, label: String, active: Bool = false,
                          prominent: Bool = false) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
            Text(label)
                .font(.system(size: 10))
                .lineLimit(1)
        }
        .frame(width: 56)
        .padding(.vertical, 4)
        .background(prominent ? Color.accentColor.opacity(0.18)
                    : (active ? Color.accentColor.opacity(0.16) : Color.clear))
        .foregroundStyle((prominent || active) ? Color.accentColor : Color.primary)
        .cornerRadius(8)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private func editorContent(notebook nb: Notebook, page: Page) -> some View {
        // 在视图构建期（安全时机）把依赖解析为局部快照，供画布回调捕获。
        // 这些回调会在 dismantleUIView（视图销毁期）触发，闭包绝不能捕获 self：
        // 只捕获局部值/引用（InkStore、ThumbnailCache 等），避免经 @EnvironmentObject
        // 或 @Published 状态在 SwiftUI 销毁 AttributeGraph 时产生独占访问冲突而闪退。
        let ink = self.inkStore
        let docs = self.documentStore
        let cache = self.thumbCache
        let imgStore = self.imageStore
        let zoomScale = self.$pageZoomScale
        let zoomOrigin = self.$pageZoomOrigin
        let bgLevel = self.$bgLevel
        // 页面逻辑尺寸（页面点坐标，长边 1400），与导出/缩略图完全同源。
        let paper = PaperSize(rawValue: nb.paperSize) ?? .a4
        let paperAspect: CGFloat = paper.pointSize.width / max(paper.pointSize.height, 1)
        let isBlankPage = page.kind == .blank
        // 文档/图片页比例优先取缓存；缓存未命中才解析一次（随后 onAppear 写入缓存）。
        let cachedAspect: CGFloat? = self.pageAspects[page.id]
        let bgAspect: CGFloat? = isBlankPage
            ? paperAspect
            : (cachedAspect ?? docs.lightweightAspectRatio(for: page))
        let logicalSize = InkStore.logicalCanvasSize(backgroundAspect: bgAspect)
        let bgPageKey = "\(page.id.uuidString)|\(page.sourceFile ?? "")"
        let bgKey = "\(bgPageKey)|\(self.bgLevel)"
        let bgImage: UIImage? = (isBlankPage || self.bgLoadedPageKey != bgPageKey)
            ? nil : self.pageBackgroundImage

        HStack(spacing: 0) {
            // 左侧缩略栏：可隐藏，点按跳页，长按切换书签，多选复制/删除，末尾新增/粘贴。
            if self.showThumbnails {
                ThumbnailSidebar(
                    notebook: nb,
                    currentIndex: self.$currentPageIndex,
                    cache: cache,
                    inkStore: ink,
                    documentStore: self.documentStore,
                    textStore: self.textStore,
                    imageStore: imgStore,
                    editMode: self.$thumbEditMode,
                    selection: self.$thumbSelection,
                    clipboard: self.pageClipboard,
                    onSelect: { idx in self.goPage(idx) },
                    onToggleBookmark: { id in self.toggleBookmark(id, in: nb) },
                    onCopy: { self.copyPages(ids: self.thumbSelection, in: nb) },
                    onDelete: { self.deletePages(ids: self.thumbSelection, in: nb) },
                    onExportSelected: { self.exportSelectedPages(ids: self.thumbSelection, in: nb) },
                    onAddPage: { self.addPageAtEnd(in: nb) },
                    onPaste: { self.pastePages(after: nb.pages.count - 1, in: nb) }
                )
                .frame(width: 96)
                // 缩略栏始终位于画布之上：即使放大后的页面出现视觉溢出，也不能盖住缩略栏。
                .zIndex(1)
                .transition(.move(edge: .leading))
            }

            VStack(spacing: 0) {
                GeometryReader { canvasGeo in
                    ZStack(alignment: .topLeading) {
                        // 自绘视口画布：页面点坐标直存 + 整页等比 transform。
                        // 缩放/平移全部由视口层驱动，PKCanvasView 自身不滚动不缩放。
                        PageCanvasView(
                            pageID: page.id,
                            logicalSize: logicalSize,
                            config: self.config,
                            bridge: self.bridge,
                            systemToolMode: self.systemInkMode,
                            lassoActive: self.lassoActive,
                            resetZoomToken: self.resetZoomToken,
                            // 文档/图片页只显示底图：底图未就绪时不画横线网格，避免误闪纸型。
                            backgroundTemplate: isBlankPage ? nb.pageTemplate : "blank",
                            gridSpacing: CGFloat(nb.gridSpacing),
                            lineSpacing: CGFloat(nb.lineSpacing),
                            backgroundImage: bgImage,
                            // 纯文件 IO 闭包：只捕获局部 ink / page.id，绝不捕获 self。
                            loadDrawing: { ink.load(pageID: page.id) },
                            onPersist: { drawing in
                                ink.save(drawing, pageID: page.id)
                            },
                            // 缩略图失效只在编辑期（笔画变化）触发，销毁期绝不执行。
                            onInkChanged: { pid in
                                cache.invalidate(pageID: pid)
                            },
                            // 视口几何变化：只写局部 binding 快照，不捕获 self。
                            // 视口侧已做去重与异步派发；这里再比较一次，避免无意义的 SwiftUI 刷新。
                            onZoom: { scale, origin in
                                if abs(zoomScale.wrappedValue - scale) > 0.0005 {
                                    zoomScale.wrappedValue = scale
                                }
                                if abs(zoomOrigin.wrappedValue.x - origin.x) > 0.25 ||
                                   abs(zoomOrigin.wrappedValue.y - origin.y) > 0.25 {
                                    zoomOrigin.wrappedValue = origin
                                }
                            },
                            onZoomLevel: { level in
                                // 缩放档位由视口层在布局期回调：异步写回，避免在布局过程中改 SwiftUI 状态。
                                if bgLevel.wrappedValue != level {
                                    DispatchQueue.main.async {
                                        if bgLevel.wrappedValue != level {
                                            bgLevel.wrappedValue = level
                                        }
                                    }
                                }
                            },
                            onPageSwipe: { delta in
                                self.goPage(self.currentPageIndex + delta)
                            }
                        )
                        .frame(width: canvasGeo.size.width, height: canvasGeo.size.height)
                        // 换页 / 固化切底图 / 纸张尺寸变化（逻辑画布尺寸变化）时强制重建，
                        // 从磁盘重新载入页面点笔迹。
                        .id("\(page.id.uuidString)|\(page.sourceFile ?? "")|\(Int(logicalSize.width))x\(Int(logicalSize.height))")

                        // 浮动图片层：始终绘制（可见已插入图片），仅图片整理模式下接管手势。
                        ImageOverlayView(
                            pageID: page.id,
                            store: imgStore,
                            imageMode: self.imageMode && !self.lassoActive && !self.textMode,
                            selectedID: self.$selectedImageID,
                            onChange: { changed in
                                imgStore.update(changed)
                                cache.invalidate(pageID: page.id)
                            },
                            onDelete: { imageID in
                                imgStore.remove(id: imageID)
                                self.selectedImageID = nil
                                cache.invalidate(pageID: page.id)
                            },
                            onRequestCrop: { item in
                                if let img = self.imageStore.image(for: item) {
                                    self.cropTarget = item
                                    self.cropSourceImage = img
                                }
                            }
                        )
                        .id(page.id)
                        .frame(width: logicalSize.width, height: logicalSize.height)
                        .scaleEffect(self.pageZoomScale, anchor: .topLeading)
                        .offset(x: self.pageZoomOrigin.x, y: self.pageZoomOrigin.y)
                        // 非图片整理模式整层不参与命中，绝不拦截画布书写。
                        .allowsHitTesting(self.imageMode && !self.lassoActive && !self.textMode)

                        // 文字层：归一化坐标锚定整页逻辑画布（与导出/缩略图同源）。
                        if self.textMode && !self.lassoActive {
                            TextOverlayView(
                                pageID: page.id,
                                store: self.textStore,
                                textMode: true,
                                contentFrame: nil,
                                onRequestEdit: { item in self.editingText = item }
                            )
                            .id(page.id)
                            .frame(width: logicalSize.width, height: logicalSize.height)
                            .scaleEffect(self.pageZoomScale, anchor: .topLeading)
                            .offset(x: self.pageZoomOrigin.x, y: self.pageZoomOrigin.y)
                        }

                        // 套索覆盖层：在页面点坐标内工作，随整页同步缩放。
                        if self.lassoActive {
                            LassoOverlay(
                                bridge: self.bridge,
                                selection: self.$lassoSelection,
                                clipboard: self.$lassoClipboard,
                                close: { self.lassoActive = false },
                                notify: { msg in self.notice = msg },
                                showToolbar: false
                            )
                            .id(page.id)
                            .frame(width: logicalSize.width, height: logicalSize.height)
                            .scaleEffect(self.pageZoomScale, anchor: .topLeading)
                            .offset(x: self.pageZoomOrigin.x, y: self.pageZoomOrigin.y)
                        }
                    }
                    .frame(width: canvasGeo.size.width, height: canvasGeo.size.height)
                    .clipped()
                    // 套索操作条固定在视口底部（不随整页缩放，放大后仍可见可点）。
                    .overlay(alignment: .bottom) {
                        if self.lassoActive {
                            self.lassoToolbarOverlay()
                                .padding(.bottom, 8)
                        }
                    }
                }

                // 经典模式：自研工具栏（手形/粗细滑块/压感/笔锋等全部定制）。
                // 系统画笔模式：PKToolPicker 是系统浮层工具条，已占据底部，隐藏自研工具栏避免重叠。
                if !self.systemInkMode {
                    Divider()
                    InkToolbar(
                        config: self.$config,
                        canUndo: self.bridge.canUndo,
                        canRedo: self.bridge.canRedo,
                        onUndo: { self.bridge.undo() },
                        onRedo: { self.bridge.redo() },
                        onClear: { self.bridge.clear() }
                    )
                    // 翻页条并入 VStack（不再用 safeAreaInset 叠加）：
                    // 这样 GeometryReader 得到的高度就是「真正可见的画布区域」，
                    // 整页 fit 以可见区为基准，页面不会沉到工具栏下面。
                    // 系统画笔模式：PKToolPicker 是底部系统浮层，隐藏翻页条避免重叠。
                    self.pageNavigationBar(pageCount: nb.pages.count)
                }
            }
        }
        .safeAreaInset(edge: .top) {
            self.topToolStrip()
        }
        .sheet(isPresented: self.$showBookmarkJump) {
            if let nb = self.notebook {
                BookmarkJumpSheet(notebook: nb) { idx in self.goPage(idx) }
            }
        }
        .sheet(isPresented: self.$showVersionHistory) {
            VersionHistoryView()
        }
        .onAppear {
            self.rememberAspect(for: page)
            self.requestBackground(key: bgKey, pageKey: bgPageKey,
                                   page: page, isBlank: isBlankPage)
        }
        .onChange(of: bgKey) { _ in
            self.rememberAspect(for: page)
            self.requestBackground(key: bgKey, pageKey: bgPageKey,
                                   page: page, isBlank: isBlankPage)
        }
    }

    /// 记录文档/图片页的宽高比（每页只解析一次），供逻辑画布尺寸稳定计算。
    /// 范围与 InkStore.logicalCanvasSize 保持一致（允许超长表格页等极端比例）。
    private func rememberAspect(for page: Page) {
        guard page.kind != .blank, self.pageAspects[page.id] == nil else { return }
        if let a = self.documentStore.lightweightAspectRatio(for: page),
           a.isFinite, a > 0.02, a < 50 {
            self.pageAspects[page.id] = a
        }
    }

    /// 异步加载当前页底图（空白页无底图）。
    /// 文档页按缩放档位提升分辨率；旧图保留到新图就绪，避免缩放/换页闪白。
    private func requestBackground(key: String, pageKey: String, page: Page, isBlank: Bool) {
        self.bgRequestKey = key
        if isBlank {
            self.bgLoadedPageKey = pageKey
            self.pageBackgroundImage = nil
            return
        }
        let store = self.documentStore
        let level = max(1, min(6, self.bgLevel))
        var width: CGFloat = page.kind == .document ? CGFloat(level) * 1400 : 1400
        // 超长页面：按安全像素上限换算实际渲染宽度（与 DocumentStore 内部同一规则），
        // 各缩放档位若得到同一张图就不必重复渲染；也避免向 PDFKit 申请几万像素高的位图。
        if page.kind == .document, let a = store.lightweightAspectRatio(for: page) {
            width = DocumentStore.cappedBackgroundSize(aspect: a, desiredWidth: width).width
        }
        if pageKey == self.bgLoadedPageKey, self.pageBackgroundImage != nil,
           abs(self.bgLoadedPixelWidth - width) < 1 {
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let img = store.backgroundImage(for: page, targetWidth: width)
            DispatchQueue.main.async {
                guard self.bgRequestKey == key else { return }
                self.pageBackgroundImage = img
                self.bgLoadedPageKey = pageKey
                self.bgLoadedPixelWidth = width
            }
        }
    }

    // MARK: - 套索操作条（固定在视口底部，不随页面缩放）

    private func lassoToolbarOverlay() -> some View {
        HStack(spacing: 8) {
            self.lassoBarButton(String(localized: "剪切"), systemImage: "scissors") { self.lassoCut() }
            self.lassoBarButton(String(localized: "复制"), systemImage: "doc.on.doc") { self.lassoCopy() }
            self.lassoBarButton(String(localized: "粘贴"), systemImage: "doc.on.clipboard") { self.lassoPaste() }
            self.lassoBarButton(String(localized: "删除"), systemImage: "trash") { self.lassoDelete() }
            Divider().frame(height: 22)
            self.lassoBarButton(String(localized: "全选"), systemImage: "square.dashed") { self.lassoSelectAll() }
            self.lassoBarButton(String(localized: "退出套索"), systemImage: "xmark.circle") {
                self.lassoSelection = []
                self.lassoActive = false
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
    }

    private func lassoBarButton(_ title: String, systemImage: String,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: systemImage).font(.system(size: 16))
                Text(title).font(.caption2)
            }
            .frame(minWidth: 44)
        }
        .buttonStyle(.plain)
    }

    private func lassoCopy() {
        guard !self.lassoSelection.isEmpty else {
            self.notice = String(localized: "请先框选笔迹")
            return
        }
        self.lassoClipboard = LassoService.extract(self.bridge.liveDrawing,
                                                   indices: self.lassoSelection)
        self.notice = String(localized: "已复制")
    }

    private func lassoCut() {
        guard !self.lassoSelection.isEmpty else {
            self.notice = String(localized: "请先框选笔迹")
            return
        }
        let current = self.bridge.liveDrawing
        self.lassoClipboard = LassoService.extract(current, indices: self.lassoSelection)
        self.bridge.commitExternal(LassoService.remove(current, indices: self.lassoSelection))
        self.lassoSelection = []
        self.notice = String(localized: "已剪切")
    }

    private func lassoPaste() {
        guard let clip = self.lassoClipboard, !clip.strokes.isEmpty else {
            self.notice = String(localized: "剪贴板为空")
            return
        }
        let base = self.bridge.liveDrawing
        let offset = LassoService.scaleTransform(factor: 1, around: .zero)
            .concatenating(CGAffineTransform(translationX: 24, y: 24))
        let moved = LassoService.transform(clip,
                                           indices: Set(0..<clip.strokes.count),
                                           by: offset)
        let merged = LassoService.append(base, moved)
        let firstNew = base.strokes.count
        self.bridge.commitExternal(merged)
        self.lassoSelection = Set(firstNew..<merged.strokes.count)
        self.notice = String(localized: "已粘贴")
    }

    private func lassoDelete() {
        guard !self.lassoSelection.isEmpty else {
            self.notice = String(localized: "请先框选笔迹")
            return
        }
        self.bridge.commitExternal(LassoService.remove(self.bridge.liveDrawing,
                                                       indices: self.lassoSelection))
        self.lassoSelection = []
        self.notice = String(localized: "已删除选中笔迹")
    }

    private func lassoSelectAll() {
        let count = self.bridge.liveDrawing.strokes.count
        self.lassoSelection = Set(0..<count)
        self.notice = String(format: String(localized: "已选中 %d 笔"), count)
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
            Button { self.showVersionHistory = true } label: {
                Text(AppVersion.display).font(.caption2).foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "版本历史"))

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
        // 换页时复位缩放：新画布自动 fit 整页，叠加层也要回到 fit 状态以免错位。
        self.pageZoomScale = 1
        self.pageZoomOrigin = .zero
        self.bgLevel = 1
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

    /// 在笔记本末尾新增一页（缩略栏底部「新增页」入口）。
    private func addPageAtEnd(in nb: Notebook) {
        guard var changed = self.notebook else { return }
        changed.pages.append(Page(kind: .blank))
        let newIndex = changed.pages.count - 1
        self.library.update(changed)
        self.goPage(newIndex)
        self.notice = String(localized: "已在末尾新增一页")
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

    /// 切换文字模式：与套索/图片整理互斥。
    private func toggleTextMode() {
        self.textMode.toggle()
        if self.textMode {
            self.lassoActive = false
            self.lassoSelection = []
            self.imageMode = false
            self.selectedImageID = nil
        }
    }

    /// 切换图片整理模式：与套索/文字互斥。
    private func toggleImageMode() {
        self.imageMode.toggle()
        if self.imageMode {
            self.lassoActive = false
            self.lassoSelection = []
            self.textMode = false
        } else {
            self.selectedImageID = nil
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

    /// 切换套索模式：开启时清除选中、阻止翻页误触；与文字/图片整理互斥。
    private func toggleLasso() {
        self.lassoActive.toggle()
        if self.lassoActive {
            self.textMode = false
            self.imageMode = false
            self.selectedImageID = nil
        } else {
            self.lassoSelection = []
        }
    }

    // MARK: - 页面多选：复制 / 删除 / 粘贴

    /// 复制选中的页：按页序生成完整快照（笔迹/画布尺寸/文字/图片及图片二进制）。
    private func copyPages(ids: Set<UUID>, in nb: Notebook) {
        guard !ids.isEmpty else {
            self.notice = String(localized: "请先选择要复制的页面")
            return
        }
        let ink = self.inkStore
        let texts = self.textStore
        let images = self.imageStore
        var snaps: [PageSnapshot] = []
        for page in nb.pages where ids.contains(page.id) {
            let imgs = images.items(for: page.id).map { (annotation: $0, data: images.imageData(for: $0)) }
            let snap = PageSnapshot(
                page: page,
                inkData: ink.rawInkData(pageID: page.id),
                canvasData: ink.rawCanvasData(pageID: page.id),
                inkSchemaData: ink.schemaMarkData(pageID: page.id),
                texts: texts.items(for: page.id),
                images: imgs
            )
            snaps.append(snap)
        }
        self.pageClipboard.copy(snaps)
        self.thumbSelection = []
        self.thumbEditMode = false
        self.notice = String(format: String(localized: "已复制 %d 页"), snaps.count)
    }

    /// 删除选中的页：按稳定 id 删除，禁止删空（至少保留一页）。
    private func deletePages(ids: Set<UUID>, in nb: Notebook) {
        guard !ids.isEmpty else {
            self.notice = String(localized: "请先选择要删除的页面")
            return
        }
        var changed = nb
        let removable = changed.pages.filter { ids.contains($0.id) }
        guard !removable.isEmpty else { return }
        // 至少保留一页：若要删光，留第一页。
        var idsToDelete = ids
        if removable.count == changed.pages.count, let first = changed.pages.first {
            idsToDelete.remove(first.id)
        }
        let ink = self.inkStore
        let texts = self.textStore
        let images = self.imageStore
        for page in changed.pages where idsToDelete.contains(page.id) {
            ink.remove(pageID: page.id)
            texts.remove(pageID: page.id)
            images.remove(pageID: page.id)
        }
        changed.pages.removeAll { idsToDelete.contains($0.id) }
        if changed.pages.isEmpty { changed.pages = [Page(kind: .blank)] }

        // 当前页若被删除，落到紧邻的下一页（或末页）。
        if let cur = self.currentPage, idsToDelete.contains(cur.id) {
            self.currentPageIndex = min(self.currentPageIndex, changed.pages.count - 1)
        } else if let curID = self.currentPage?.id {
            self.currentPageIndex = max(0, changed.pages.firstIndex(where: { $0.id == curID }) ?? 0)
        }
        self.pageZoomScale = 1
        self.pageZoomOrigin = .zero
        self.thumbSelection = []
        self.thumbEditMode = false
        self.library.update(changed)
        self.notice = String(format: String(localized: "已删除 %d 页"), idsToDelete.count)
    }

    /// 把剪贴板中的页粘贴到 afterIndex 之后，粘贴页使用全新 id 与独立素材。
    private func pastePages(after afterIndex: Int, in nb: Notebook) {
        let snaps = self.pageClipboard.snapshots
        guard !snaps.isEmpty else {
            self.notice = String(localized: "剪贴板中没有页面")
            return
        }
        var changed = nb
        let ink = self.inkStore
        let texts = self.textStore
        let images = self.imageStore
        let insertAt = min(max(0, afterIndex + 1), changed.pages.count)
        var newPages: [Page] = []
        for snap in snaps {
            var page = snap.page
            let newID = UUID()
            page.id = newID
            page.isBookmarked = false

            // 笔迹与画布尺寸按新 id 落盘；坐标系标记一并复制，避免粘贴页被二次迁移。
            ink.writeRawInkData(snap.inkData, pageID: newID)
            ink.writeRawCanvasData(snap.canvasData, pageID: newID)
            ink.writeSchemaMark(snap.inkSchemaData, pageID: newID)

            // 文档/整页图片素材：复用原文件（相对路径不变，只读共享，删除页不会删素材）。
            // 文字对象：复制并改挂新页 id。
            for var t in snap.texts {
                t.id = UUID()
                t.pageID = newID
                _ = texts.add(t)
            }
            // 浮动图片：复制图片二进制到新素材文件，复制注释并改挂新页 id。
            for entry in snap.images {
                guard let data = entry.data,
                      let rel = images.saveImageData(data, ext: (entry.annotation.assetFile as NSString).pathExtension) else { continue }
                var ann = entry.annotation
                ann.id = UUID()
                ann.pageID = newID
                ann.assetFile = rel
                _ = images.add(ann)
            }
            newPages.append(page)
        }
        changed.pages.insert(contentsOf: newPages, at: insertAt)
        self.library.update(changed)
        self.goPage(insertAt)
        self.thumbSelection = []
        self.thumbEditMode = false
        self.notice = String(format: String(localized: "已粘贴 %d 页"), newPages.count)
    }

    /// 插入图案 / 签名：按笔迹真实包围盒等比缩放并居中，合并进当前页笔迹。
    /// sourceSize 保留以兼容调用方，但不再作为缩放基准——签名笔迹坐标原点未必在 (0,0)，
    /// 用名义尺寸会导致过大且偏位。
    private func insertSticker(_ source: PKDrawing, sourceSize: CGFloat) {
        guard !source.strokes.isEmpty else { return }
        let base = self.bridge.liveDrawing
        // 用当前设备显示尺寸定位（与 liveDrawing 同坐标系），不用逻辑画布尺寸。
        let canvasSize: CGSize = self.bridge.currentDisplaySize.width > 4
            ? self.bridge.currentDisplaySize
            : CGSize(width: 800, height: 1100)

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

    /// v3.28：捕获单页完整内容快照（固化前），供撤销/重做恢复。
    private func capturePageContentSnapshot(page: Page) -> PageContentSnapshot {
        let ink = self.inkStore
        let texts = self.textStore
        let imgs = self.imageStore
        let images = imgs.items(for: page.id).map {
            (annotation: $0, data: imgs.imageData(for: $0))
        }
        return PageContentSnapshot(
            page: page,
            inkData: ink.rawInkData(pageID: page.id),
            canvasData: ink.rawCanvasData(pageID: page.id),
            inkSchemaData: ink.schemaMarkData(pageID: page.id),
            texts: texts.items(for: page.id),
            images: images
        )
    }

    /// v3.28：恢复单页完整内容快照（撤销/重做固化时调用）。
    /// 还原 page 元数据 + ink/text/image 三层；固化生成的临时底图保留（孤立文件，不影响功能）。
    private func restorePageContentSnapshot(_ snap: PageContentSnapshot) {
        guard var changed = self.notebook else { return }
        let pageID = snap.page.id
        guard let idx = changed.pages.firstIndex(where: { $0.id == pageID }) else { return }

        let ink = self.inkStore
        let texts = self.textStore
        let imgs = self.imageStore

        // 1) 笔迹：有原始字节则恢复；无（重做固化后的空态）则主动删除笔迹/schema/画布文件。
        if let inkData = snap.inkData {
            ink.writeRawInkData(inkData, pageID: pageID)
            ink.writeRawCanvasData(snap.canvasData, pageID: pageID)
            ink.writeSchemaMark(snap.inkSchemaData, pageID: pageID)
        } else {
            ink.remove(pageID: pageID)
        }

        // 2) 文字：先清空该页，再逐条恢复。
        texts.remove(pageID: pageID)
        for var t in snap.texts {
            t.pageID = pageID
            _ = texts.add(t)
        }

        // 3) 浮动图片：先清空该页（会删二进制），再用快照里的数据重建素材。
        imgs.remove(pageID: pageID)
        for (annotation, data) in snap.images {
            guard let data, let rel = imgs.saveImageData(data) else { continue }
            var item = annotation
            item.pageID = pageID
            item.assetFile = rel
            _ = imgs.add(item)
        }

        // 4) 页面元数据还原（kind/sourceFile/sourcePage 回到固化前）。
        var restored = snap.page
        restored.isBookmarked = changed.pages[idx].isBookmarked
        changed.pages[idx] = restored
        self.library.update(changed)

        // 5) 刷新缩略图与画布：sourceFile 变化会让画布 .id 变化并重新加载笔迹。
        self.thumbCache.regenerate(page: restored, notebook: changed, inkStore: ink,
                                   documentStore: self.documentStore,
                                   textStore: texts, imageStore: imgs)
        self.pageZoomScale = 1
        self.pageZoomOrigin = .zero
        self.bgLevel = 1
    }

    /// 固化标注（新旧图层合并）：把当前页的「底图 + 笔迹 + 文字 + 浮动图片」
    /// 合成为一张位图并替换该页底图，随后清空笔迹/文字/图片三层。
    /// 结果：标注永久烘焙进原文件，跨终端备份恢复搬运的是一张完整图，
    /// 标注与原文一体化，彻底不再依赖任何坐标换算。
    private func flattenCurrentPage() {
        guard let page = self.currentPage, let nb = self.notebook else { return }
        // 只读磁盘原始逻辑笔迹即可（导出器就是用它 1:1 对齐底图的），
        // 不碰 bridge 内存画布，避免销毁期状态写入。
        let ink = self.inkStore
        let hasInk = !ink.load(pageID: page.id).strokes.isEmpty
        let hasText = !self.textStore.items(for: page.id).isEmpty
        let hasImage = !self.imageStore.items(for: page.id).isEmpty
        guard hasInk || hasText || hasImage else {
            self.notice = String(localized: "本页没有需要固化的标注")
            return
        }

        self.isFlattening = true
        // v3.28：固化前捕获整页完整快照，供撤销/重做恢复。
        let beforeSnapshot = self.capturePageContentSnapshot(page: page)
        // 捕获值快照到后台合成（UIKit 绘图可在后台线程），主线程回写。
        let docs = self.documentStore
        let texts = self.textStore
        let imgs = self.imageStore
        let cache = self.thumbCache
        let library = self.library
        let pageID = page.id
        DispatchQueue.global(qos: .userInitiated).async {
            let composite = NotebookExporter.flattenedImage(
                for: page, notebook: nb, inkStore: ink,
                documentStore: docs, textStore: texts, imageStore: imgs
            )
            let result: Result<String, Error>
            do { result = .success(try docs.saveFlattenedImage(composite)) }
            catch { result = .failure(error) }

            DispatchQueue.main.async {
                self.isFlattening = false
                switch result {
                case .failure:
                    self.notice = String(localized: "固化失败")
                case .success(let rel):
                    // 换底图前先把内存画布清空并落盘：否则换页/退出时
                    // dismantleUIView 会把旧 drawing 回写，重新覆盖出一层笔迹。
                    self.bridge.commitExternal(PKDrawing())
                    // v3.28：清空画布产生的那次 ink 撤销不适合单独保留（撤销它会只恢复笔迹、
                    // 不还原底图），清掉它，改为压入一条完整的「固化前页面快照」作为可撤销步骤。
                    self.bridge.forgetPage(pageID)
                    ink.remove(pageID: pageID)
                    texts.remove(pageID: pageID)
                    imgs.remove(pageID: pageID)

                    var changed = nb
                    if let idx = changed.pages.firstIndex(where: { $0.id == pageID }) {
                        changed.pages[idx].kind = .image
                        changed.pages[idx].sourceFile = rel
                        changed.pages[idx].sourcePage = nil
                    }
                    // 旧画布即将因 sourceFile 变化被销毁：其内存 drawing 已是空态，
                    // 不得在销毁时再落盘一次（避免残留空笔迹文件覆盖后续撤销恢复）。
                    self.bridge.invalidateCurrentCanvasSave()
                    library.update(changed)
                    // v3.28：把固化转换（前/后两态）压入撤销栈，固化现在可撤销/重做。
                    let afterPage = changed.pages.first { $0.id == pageID } ?? page
                    self.bridge.commitFlatten(before: beforeSnapshot, afterPage: afterPage)
                    cache.regenerate(page: changed.pages.first { $0.id == pageID } ?? page,
                                     notebook: changed, inkStore: ink,
                                     documentStore: docs, textStore: texts, imageStore: imgs)
                    self.notice = String(localized: "标注已固化到原文件，可撤销；跨终端恢复将保持一体")
                }
            }
        }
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
        let texts = self.textStore
        let imgs = self.imageStore
        DispatchQueue.global(qos: .userInitiated).async {
            let result: Result<URL, Error>
            do {
                result = .success(try NotebookExporter.export(notebook: nb, inkStore: ink,
                                                              documentStore: docs,
                                                              textStore: texts,
                                                              imageStore: imgs))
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

    /// 导出缩略栏选中的页为一个 PDF：按笔记本原有顺序筛选，后台合成后弹分享面板。
    private func exportSelectedPages(ids: Set<UUID>, in nb: Notebook) {
        let ordered = nb.pages.filter { ids.contains($0.id) }
        guard !ordered.isEmpty else {
            self.notice = String(localized: "请先选择要导出的页面")
            return
        }
        self.isExporting = true
        let ink = self.inkStore
        let docs = self.documentStore
        let texts = self.textStore
        let imgs = self.imageStore
        DispatchQueue.global(qos: .userInitiated).async {
            let result: Result<URL, Error>
            do {
                result = .success(try NotebookExporter.exportSelected(
                    ordered, of: nb, inkStore: ink, documentStore: docs,
                    textStore: texts, imageStore: imgs
                ))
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

    /// 在当前页插入一张缩小的浮动图片（不占满整页），并进入图片整理模式选中它。
    private func insertImage(data: Data) {
        guard let page = self.currentPage,
              let image = UIImage(data: data),
              let rel = self.imageStore.saveImageData(data, ext: "jpg") else {
            self.importMessage = String(localized: "插入失败")
            return
        }
        let aspect = Double(image.size.height / max(1, image.size.width))
        // 默认宽度约 38%，居中放置，避免占满整页。
        let ann = ImageAnnotation(
            pageID: page.id,
            assetFile: rel,
            x: 0.5, y: 0.5,
            width: 0.38,
            aspect: aspect,
            rotation: 0
        )
        _ = self.imageStore.add(ann)
        self.thumbCache.invalidate(pageID: page.id)
        self.imageMode = true
        self.textMode = false
        self.lassoActive = false
        self.selectedImageID = ann.id
        self.importMessage = String(localized: "已插入图片，可点选后拖动/缩放/旋转/裁剪")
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
        let dir = self.library.directory(for: self.notebookID)
        let store = InkStore(directory: dir)
        store.remove(pageID: id)                       // 删除该页笔迹文件
        TextStore(directory: dir).remove(pageID: id)   // 删除该页文字对象
        ImageAnnotationStore(directory: dir).remove(pageID: id) // 删除该页浮动图片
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

/// 页面缩略图缓存：后台异步生成，按 pageID 存储。
/// v3.14：书写/标记引起的笔迹变化不再删除旧缩略图（避免左侧缩略栏转圈），
/// 而是保留旧图并在停笔后去抖、后台静默重建、无缝替换。
private final class ThumbnailCache: ObservableObject {
    @Published private(set) var images: [UUID: UIImage] = [:]
    /// 正在生成中的页，避免重复任务。
    private var generating: Set<UUID> = []
    /// 等待去抖重建的脏页。
    private var pendingRebuild: Set<UUID> = []
    /// 每页独立的去抖工作项：书写期间不断重置，停笔后才真正重建。
    private var debounceWork: [UUID: DispatchWorkItem] = [:]
    /// 通用渲染器：按 pageID 渲染任意页。由 ensure/regenerate 注入最新上下文；
    /// 笔迹与浮动图片从 store 实时读取，因此重建时能拿到最新内容。
    private var renderPage: ((UUID) -> UIImage?)?

    func image(for pageID: UUID) -> UIImage? { images[pageID] }

    /// 笔迹/标注发生变化：保留旧缩略图，去抖后在后台重建。
    /// 关键：这里不触碰 @Published images，书写期间缩略栏完全不重绘、不转圈。
    func invalidate(pageID: UUID) {
        // 尚无渲染上下文（该页从未生成过）时退回旧逻辑，交给 cell 的 onAppear 生成。
        guard renderPage != nil else {
            images.removeValue(forKey: pageID)
            return
        }
        pendingRebuild.insert(pageID)
        debounceWork[pageID]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.debounceWork[pageID] = nil
            guard self.pendingRebuild.remove(pageID) != nil,
                  !self.generating.contains(pageID) else { return }
            self.generating.insert(pageID)
            self.render(pageID: pageID)
        }
        debounceWork[pageID] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    /// 换底图（固化）后强制重新生成该页缩略图：不走去抖，立即重建。
    func regenerate(page: Page, notebook: Notebook, inkStore: InkStore,
                    documentStore: DocumentStore, textStore: TextStore?,
                    imageStore: ImageAnnotationStore) {
        debounceWork[page.id]?.cancel()
        debounceWork[page.id] = nil
        pendingRebuild.remove(page.id)
        generating.remove(page.id)
        installRenderer(notebook: notebook, inkStore: inkStore,
                        documentStore: documentStore, textStore: textStore,
                        imageStore: imageStore)
        generating.insert(page.id)
        render(pageID: page.id)
    }

    /// 确保某页缩略图存在；不存在则后台生成后回主线程发布（首次加载仍显示转圈）。
    func ensure(page: Page, notebook: Notebook, inkStore: InkStore,
                documentStore: DocumentStore, textStore: TextStore?,
                imageStore: ImageAnnotationStore) {
        installRenderer(notebook: notebook, inkStore: inkStore,
                        documentStore: documentStore, textStore: textStore,
                        imageStore: imageStore)
        guard images[page.id] == nil, !generating.contains(page.id) else { return }
        generating.insert(page.id)
        render(pageID: page.id)
    }

    /// 刷新通用渲染器（捕获最新 notebook 快照；笔迹/图片从 store 实时读取）。
    private func installRenderer(notebook: Notebook, inkStore: InkStore,
                                 documentStore: DocumentStore, textStore: TextStore?,
                                 imageStore: ImageAnnotationStore) {
        renderPage = { pid in
            guard let p = notebook.pages.first(where: { $0.id == pid }) else { return nil }
            return NotebookExporter.thumbnail(
                for: p, notebook: notebook, inkStore: inkStore,
                documentStore: documentStore, textStore: textStore,
                imageStore: imageStore
            )
        }
    }

    /// 后台渲染单页并回主线程发布；主线程只做一次字典写入。
    private func render(pageID: UUID) {
        let renderer = renderPage
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let img = renderer?(pageID)
            DispatchQueue.main.async {
                self?.generating.remove(pageID)
                if let img { self?.images[pageID] = img }
            }
        }
    }
}

/// 左侧缩略栏：纵向滚动显示每页缩略图。
/// 普通模式：点按跳页、长按切换书签；编辑模式：点按多选，顶部复制/删除，底部新增/粘贴。
private struct ThumbnailSidebar: View {
    let notebook: Notebook
    @Binding var currentIndex: Int
    @ObservedObject var cache: ThumbnailCache
    let inkStore: InkStore
    let documentStore: DocumentStore
    let textStore: TextStore?
    let imageStore: ImageAnnotationStore
    @Binding var editMode: Bool
    @Binding var selection: Set<UUID>
    @ObservedObject var clipboard: PageClipboard
    let onSelect: (Int) -> Void
    let onToggleBookmark: (UUID) -> Void
    let onCopy: () -> Void
    let onDelete: () -> Void
    let onExportSelected: () -> Void
    let onAddPage: () -> Void
    let onPaste: () -> Void

    private func toggle(_ id: UUID) {
        if self.selection.contains(id) { self.selection.remove(id) } else { self.selection.insert(id) }
    }

    var body: some View {
        VStack(spacing: 0) {
            // 编辑模式工具条：全选 / 复制 / 删除 / 导出所选页 PDF（两行排布避免窄栏溢出）。
            if self.editMode {
                VStack(spacing: 6) {
                    HStack(spacing: 6) {
                        Button {
                            self.selection = Set(self.notebook.pages.map { $0.id })
                        } label: {
                            Image(systemName: "checkmark.rectangle.stack").font(.caption)
                        }
                        .buttonStyle(.bordered)

                        Button {
                            self.onCopy()
                        } label: {
                            Image(systemName: "doc.on.doc").font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .disabled(self.selection.isEmpty)
                    }

                    HStack(spacing: 6) {
                        Button(role: .destructive) {
                            self.onDelete()
                        } label: {
                            Image(systemName: "trash").font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .disabled(self.selection.isEmpty)

                        Button {
                            self.onExportSelected()
                        } label: {
                            Image(systemName: "square.and.arrow.up").font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .disabled(self.selection.isEmpty)
                        .accessibilityLabel(String(localized: "导出所选页 PDF"))
                    }
                }
                .padding(.vertical, 6)
            }

            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(Array(notebook.pages.enumerated()), id: \.element.id) { i, page in
                        let isCurrent = i == self.currentIndex
                        let isSelected = self.selection.contains(page.id)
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
                                    .stroke(
                                        self.editMode
                                            ? (isSelected ? Color.orange : Color.gray.opacity(0.4))
                                            : (isCurrent ? Color.accentColor : Color.clear),
                                        lineWidth: self.editMode ? 3 : 2.5
                                    )
                            )
                            .overlay(alignment: .topLeading) {
                                if self.editMode {
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                        .font(.caption)
                                        .foregroundStyle(isSelected ? Color.orange : Color.gray)
                                        .padding(2)
                                }
                            }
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
                        .onTapGesture {
                            if self.editMode { self.toggle(page.id) } else { self.onSelect(i) }
                        }
                        .onLongPressGesture {
                            if self.editMode { self.toggle(page.id) } else { self.onToggleBookmark(page.id) }
                        }
                        .onAppear {
                            self.cache.ensure(page: page, notebook: notebook,
                                              inkStore: self.inkStore,
                                              documentStore: self.documentStore,
                                              textStore: self.textStore,
                                              imageStore: self.imageStore)
                        }
                    }

                    // 末尾操作：新增页 / 粘贴页。
                    VStack(spacing: 8) {
                        Button {
                            self.onAddPage()
                        } label: {
                            Label(String(localized: "新增页"), systemImage: "plus.circle")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        Button {
                            self.onPaste()
                        } label: {
                            Label(String(localized: "粘贴页"), systemImage: "doc.on.clipboard")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .disabled(!self.clipboard.hasContent)
                    }
                    .padding(.top, 4)
                }
                .padding(.vertical, 10)
            }

            // 底部模式切换按钮。
            Button {
                self.editMode.toggle()
                if !self.editMode { self.selection = [] }
            } label: {
                Label(
                    self.editMode ? String(localized: "完成") : String(localized: "选择页"),
                    systemImage: self.editMode ? "checkmark.circle.fill" : "square.stack"
                )
                .font(.caption)
            }
            .buttonStyle(.borderedProminent)
            .padding(.vertical, 6)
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
