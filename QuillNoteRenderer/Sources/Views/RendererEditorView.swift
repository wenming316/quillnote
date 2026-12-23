import SwiftUI
import PencilKit

/// 编辑器（新工程渲染层承载）。
struct RendererEditorView: View {
    let documentID: UUID

    @EnvironmentObject private var library: RendererLibrary
    @Environment(\.dismiss) private var dismiss

    @State private var pageIndex = 0
    @State private var pen = RendererPen()
    @State private var loadedPageID: UUID?
    @State private var loadedDrawing = PKDrawing()
    @StateObject private var host = CanvasHost()
    @StateObject private var saver: InkSaver

    @State private var showPages = false
    @State private var showRenameAlert = false
    @State private var renameText = ""
    @State private var exportResult: ExportResult?
    @State private var showExportError = false

    init(documentID: UUID) {
        self.documentID = documentID
        let directory = RendererStore.documentDirectory(for: documentID)
        _saver = StateObject(wrappedValue: InkSaver(store: RendererInkStore(directory: directory)))
    }

    private var document: RendererDocument? {
        library.documents.first { $0.id == documentID }
    }

    private var safeIndex: Int {
        guard let doc = document, !doc.pages.isEmpty else { return 0 }
        return min(max(pageIndex, 0), doc.pages.count - 1)
    }

    private var currentPage: RendererPage? {
        guard let doc = document, doc.pages.indices.contains(safeIndex) else { return nil }
        return doc.pages[safeIndex]
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ZStack {
                Color(UIColor.secondarySystemBackground)
                if let page = currentPage, loadedPageID == page.id {
                    PageCanvasView(
                        logicalSize: RendererGeometry.logicalSize,
                        initialDrawing: loadedDrawing,
                        pen: pen,
                        paper: page.paper,
                        host: host,
                        onDrawingChanged: { drawing in
                            saver.schedule(pageID: page.id, drawing: drawing)
                        }
                    )
                    .id(page.id)
                }
            }
            bottomBar
        }
        .background(Color(UIColor.systemBackground))
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { loadCurrentPage() }
        .onChange(of: currentPage?.id) { _ in loadCurrentPage() }
        .onDisappear {
            host.flush()
            saver.flush()
        }
        .sheet(isPresented: $showPages) {
            RendererPagePanel(documentID: documentID, pageIndex: $pageIndex, store: saver.store)
        }
        .sheet(item: $exportResult) { result in
            ExportDoneSheet(result: result)
        }
        .alert("重命名笔记", isPresented: $showRenameAlert) {
            TextField("笔记名称", text: $renameText)
            Button("取消", role: .cancel) {}
            Button("保存") {
                library.rename(documentID, to: renameText)
            }
        }
        .alert("导出失败", isPresented: $showExportError) {
            Button("好", role: .cancel) {}
        } message: {
            Text("无法写入 PDF 文件，请重试。")
        }
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(document?.title ?? "笔记")
                    .font(.headline)
                    .lineLimit(1)
                Button {
                    host.flush()
                    saver.flush()
                    showPages = true
                } label: {
                    HStack(spacing: 3) {
                        Text("第 \(safeIndex + 1)/\(document?.pages.count ?? 0) 页 · 缩放 \(host.zoomPercent)%")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(.secondary)
                    }
                }
            }

            Spacer()

            Button { host.undo() } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            .disabled(!host.canUndo)

            Button { host.redo() } label: {
                Image(systemName: "arrow.uturn.forward")
            }
            .disabled(!host.canRedo)

            Button { host.fit() } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }

            Menu {
                Button {
                    exportPDF()
                } label: {
                    Label("导出 PDF", systemImage: "doc.richtext")
                }
                Button {
                    renameText = document?.title ?? ""
                    showRenameAlert = true
                } label: {
                    Label("重命名笔记", systemImage: "pencil")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 17, weight: .regular))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.thinMaterial)
    }

    // MARK: - 底栏

    private var bottomBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                ForEach(RendererPen.Kind.allCases) { kind in
                    Button {
                        pen.kind = kind
                    } label: {
                        Image(systemName: kind.symbol)
                            .font(.system(size: 16, weight: .medium))
                            .frame(width: 34, height: 32)
                            .background(
                                pen.kind == kind ? Color.accentColor.opacity(0.18) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 7)
                            )
                    }
                    .foregroundColor(pen.kind == kind ? Color.accentColor : Color.primary)
                    .accessibilityLabel(kind.title)
                }

                Spacer(minLength: 4)

                Menu {
                    ForEach(PaperKind.allCases) { kind in
                        Button {
                            changePaper(kind)
                        } label: {
                            Label(kind.title, systemImage: kind.symbol)
                        }
                    }
                } label: {
                    Image(systemName: "square.grid.3x3")
                        .font(.system(size: 16, weight: .medium))
                }

                Button { host.clear() } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 16, weight: .medium))
                }

                Button { addPage() } label: {
                    Image(systemName: "plus.rectangle.on.rectangle")
                        .font(.system(size: 16, weight: .medium))
                }
            }

            if pen.kind != .hand && pen.kind != .eraser {
                HStack(spacing: 8) {
                    ForEach(RendererPalette.colors, id: \.self) { hex in
                        Button {
                            pen.colorHex = hex
                        } label: {
                            Circle()
                                .fill(Color(hex: hex))
                                .frame(width: 22, height: 22)
                                .overlay(
                                    Circle().stroke(
                                        pen.colorHex == hex ? Color.accentColor : Color.secondary.opacity(0.25),
                                        lineWidth: 2
                                    )
                                )
                        }
                    }
                    Spacer()
                }

                HStack(spacing: 8) {
                    Image(systemName: "scribble.variable")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Slider(
                        value: Binding(
                            get: { Double(pen.width) },
                            set: { pen.width = CGFloat($0) }
                        ),
                        in: 0.5...40
                    )
                    Text(String(format: "%.1f", pen.width))
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(.secondary)
                        .frame(width: 34, alignment: .trailing)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(.thinMaterial)
    }

    // MARK: - 页面操作

    private func loadCurrentPage() {
        guard let doc = document, doc.pages.indices.contains(safeIndex) else {
            loadedPageID = nil
            return
        }
        let page = doc.pages[safeIndex]
        if loadedPageID == page.id { return }
        host.flush()
        saver.flush()
        loadedDrawing = saver.store.load(pageID: page.id)
        loadedPageID = page.id
    }

    private func addPage() {
        guard var doc = document else { return }
        host.flush()
        saver.flush()
        doc.pages.append(RendererPage(paper: .ruled))
        doc.modifiedAt = Date()
        library.update(doc)
        pageIndex = doc.pages.count - 1
    }

    private func changePaper(_ kind: PaperKind) {
        guard var doc = document, doc.pages.indices.contains(safeIndex) else { return }
        let idx = safeIndex
        let page = doc.pages[idx]
        if page.paper == kind { return }
        doc.pages[idx].paper = kind
        doc.modifiedAt = Date()
        library.update(doc)
    }

    // MARK: - 导出

    private func exportPDF() {
        guard let doc = document else { return }
        host.flush()
        saver.flush()
        if let result = RendererExport.exportPDF(
            document: doc,
            store: saver.store,
            logicalSize: RendererGeometry.logicalSize
        ) {
            exportResult = result
        } else {
            showExportError = true
        }
    }
}
