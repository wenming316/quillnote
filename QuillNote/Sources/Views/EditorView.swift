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
        // 关键：这些回调会在 dismantleUIView（视图销毁期）触发，闭包绝不能捕获 self，
        // 否则会经 self.inkStore 访问 @EnvironmentObject、经 self.thumbCache 写 @Published，
        // 与 SwiftUI 销毁 AttributeGraph 时产生独占访问冲突而闪退。
        let ink = self.inkStore
        let docs = self.documentStore
        let cache = self.thumbCache
        let imgStore = self.imageStore
        let zoomScale = self.$pageZoomScale
        let zoomOrigin = self.$pageZoomOrigin
        // 底图宽高比：文档/图片页读实际比例；空白页用笔记本纸张比例（v3.16）。
        // 空白页纳入设备无关逻辑坐标后，笔迹随纸张版面等比缩放，
        // 有/无缩略栏、导出 PDF 的版面与横线密度才能完全一致。
        // 只捕获值快照，不捕获 self。
        let paper = PaperSize(rawValue: nb.paperSize) ?? .a4
        let paperAspect: CGFloat = paper.pointSize.width / paper.pointSize.height
        let isBlankPage = page.kind == .blank
        let bgAspect: CGFloat? = isBlankPage ? paperAspect : docs.lightweightAspectRatio(for: page)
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
                // 缩略栏始终位于画布之上：即使放大后的装饰层出现视觉溢出，也不能盖住缩略栏。
                .zIndex(1)
                .transition(.move(edge: .leading))
            }

            VStack(spacing: 0) {
                GeometryReader { canvasGeo in
                // docFrame = 文档底图在「整块可用画布」中 aspectFit 后的实际矩形，
                // 与 InkStore.fittedRect、AssetPageBackground.scaledToFit 完全同规则。
                // v3.17：docFrame 只作为「笔迹/底图坐标锚点」，不再用来裁剪画布可视区。
                // 画布 view 铺满整块可用区域（可见区最大化），放大后可自由平移浏览，
                // 标记仍锚定 docFrame（文档版面逻辑坐标），平移时随文档一起移动。
                // 空白页沿用整块画布，行为不变。
                let docFrame: CGRect = {
                    guard let a = bgAspect, a > 0.05, a < 20,
                          canvasGeo.size.width > 4, canvasGeo.size.height > 4 else {
                        return CGRect(origin: .zero, size: canvasGeo.size)
                    }
                    let scale = min(canvasGeo.size.width / a, canvasGeo.size.height)
                    let w = a * scale, h = scale
                    return CGRect(x: (canvasGeo.size.width - w) / 2,
                                  y: (canvasGeo.size.height - h) / 2,
                                  width: w, height: h)
                }()
                // v3.17：文档/图片页画布铺满整块可用区域（可见区最大化），
                // 放大后可自由平移浏览到右/下边缘；docFrame 仍作为笔迹坐标锚点。
                // 空白页保持纸型版面矩形（v3.16 行为），维持纸张比例与横线密度一致。
                let canvasFrame: CGRect = isBlankPage
                    ? docFrame
                    : CGRect(origin: .zero, size: canvasGeo.size)
                ZStack(alignment: .topLeading) {
                    // 空白页用纸型背景；文档/图片页渲染素材图。批注层不变，走同一套稳定逻辑。
                    // 背景层随画布一起缩放：套用与 UIKit zoomed view 完全相同的变换，
                    // 使纸型网格/底图与笔迹在任意缩放级别都精确对齐。
                    Group {
                        if page.kind == .blank {
                            PaperBackground(template: nb.pageTemplate,
                                            gridSpacing: CGFloat(nb.gridSpacing),
                                            lineSpacing: CGFloat(nb.lineSpacing),
                                            musicSpacing: CGFloat(nb.lineSpacing) / 4,
                                            // 屏幕横线按逻辑画布同一基准缩放，与导出 PDF 密度一致。
                                            displayScale: docFrame.height /
                                                InkStore.logicalCanvasSize(backgroundAspect: paperAspect).height)
                        } else {
                            AssetPageBackground(page: page, store: self.documentStore,
                                                zoomScale: zoomScale.wrappedValue)
                                // 固化后 sourceFile 变化 → 强制重建背景，重新加载合成后的新图。
                                // 注意：不要把 zoomScale 放进 id，否则每次缩放都重建视图（丢失缓存、闪白）。
                                .id("\(page.id.uuidString)-\(page.sourceFile ?? "")")
                        }
                    }
                    // 纯装饰背景不参与触摸命中；放大后即使图层有视觉溢出，也绝不会抢走缩略栏的点击/滑动。
                    .allowsHitTesting(false)
                    .scaleEffect(zoomScale.wrappedValue, anchor: .topLeading)
                    .offset(x: zoomOrigin.wrappedValue.x, y: zoomOrigin.wrappedValue.y)
                    InkCanvasView(
                        pageID: page.id,
                        config: self.config,
                        bridge: self.bridge,
                        displaySize: canvasFrame.size,
                        backgroundAspect: bgAspect,
                        // 纯文件 IO 闭包：只捕获局部 ink 快照，绝不捕获 self。
                        // 该闭包会在视图销毁（返回/换页）时由 dismantleUIView 调用。
                        // displaySize 来自 GeometryReader（可靠），用于把设备坐标笔迹
                        // 归一化为设备无关的逻辑坐标，备份/恢复跨分辨率恒定。
                        onSave: { drawing, pageID, displaySize, aspect in
                            ink.save(drawing, pageID: pageID,
                                     displaySize: displaySize, backgroundAspect: aspect)
                        },
                        load: { pageID in
                            // v3.36：显示用途兜最小可见线宽（尺寸无效时的兜底加载路径）。
                            ink.loadForDisplay(pageID: pageID)
                        },
                        // 完整还原：每次从磁盘逻辑坐标重新映射到当前设备画布，幂等不叠加。
                        loadFitted: { pageID, displaySize, aspect in
                            ink.load(pageID: pageID, displaySize: displaySize,
                                     backgroundAspect: aspect, isBlank: isBlankPage)
                        },
                        // 缩略图失效只在编辑期（笔画变化）触发，销毁期绝不执行。
                        onInkChanged: { pageID in
                            cache.invalidate(pageID: pageID)
                        },
                        lassoActive: self.lassoActive,
                        onPageSwipe: { delta in
                            self.goPage(self.currentPageIndex + delta)
                        },
                        systemToolMode: self.systemInkMode,
                        resetZoomToken: self.resetZoomToken,
                        // 缩放同步：只写局部 binding 快照，不捕获 self。
                        onZoom: { scale, origin in
                            zoomScale.wrappedValue = scale
                            zoomOrigin.wrappedValue = origin
                        }
                    )
                    // 换页强制销毁重建，确保加载的是新页笔迹、旧页在 dismantle 时落盘。
                    // v3.28：sourceFile 纳入 id —— 固化/撤销固化会切换底图（sourceFile 变化），
                    // 强制画布重建并从恢复后的逻辑笔迹重新加载，避免画布停留在旧的空/旧笔迹状态。
                    .id("\(page.id.uuidString)|\(page.sourceFile ?? "")")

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
                            // 文档页画布铺满，需要把归一化坐标锚定到 docFrame；
                            // 空白页 ZStack 本就等于 docFrame，内部坐标已从 0 起，无需偏移。
                            contentFrame: isBlankPage ? nil : docFrame,
                            onRequestEdit: { item in self.editingText = item }
                        )
                        .id(page.id)
                        .scaleEffect(zoomScale.wrappedValue, anchor: .topLeading)
                        .offset(x: zoomOrigin.wrappedValue.x, y: zoomOrigin.wrappedValue.y)
                    }

                    // 浮动图片层：图片模式下点选图片并裁剪/缩放/旋转/移动。随画布一起缩放。
                    // 非图片模式整层穿透，不挡手写；始终绘制以便能看到已插入的图片。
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
                        },
                        // 文档页画布铺满，需把图片归一化坐标锚定到 docFrame；空白页无需偏移。
                        contentFrame: isBlankPage ? nil : docFrame
                    )
                    .id(page.id)
                    .scaleEffect(zoomScale.wrappedValue, anchor: .topLeading)
                    .offset(x: zoomOrigin.wrappedValue.x, y: zoomOrigin.wrappedValue.y)
                }
                // v3.17：文档/图片页画布铺满可用区域（可见区最大化），叠加层尺寸与画布一致，
                // 缩放/平移的每个变换原点仍严格重合（均以 canvasFrame 左上角为锚）。
                // 空白页 canvasFrame == docFrame（纸张版面），保持 v3.16 行为。
                // clipped 防止放大后的装饰层溢出、覆盖左侧缩略栏。
                .frame(width: canvasFrame.width, height: canvasFrame.height)
                .clipped()
                } // GeometryReader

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
                }
            }
        }
        .safeAreaInset(edge: .top) {
            self.topToolStrip()
        }
        .safeAreaInset(edge: .bottom) {
            // 系统画笔模式：PKToolPicker 是底部系统浮层，隐藏翻页条避免两条工具栏重叠。
            // 翻页仍可由左侧缩略栏、顶部"页面"按钮或双指滑动完成。
            if !self.systemInkMode {
                self.pageNavigationBar(pageCount: nb.pages.count)
            }
        }
        .sheet(isPresented: self.$showBookmarkJump) {
            if let nb = self.notebook {
                BookmarkJumpSheet(notebook: nb) { idx in self.goPage(idx) }
            }
        }
        .sheet(isPresented: self.$showVersionHistory) {
            VersionHistoryView()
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
