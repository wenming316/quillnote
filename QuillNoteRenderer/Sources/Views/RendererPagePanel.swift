import SwiftUI
import UIKit
import PencilKit

/// 页面管理面板：缩略图网格（纸张 + 笔迹），点击切页；
/// 长按菜单可复制页面 / 前移 / 后移 / 删除；右上角加页。
struct RendererPagePanel: View {
    let documentID: UUID
    @Binding var pageIndex: Int
    let store: RendererInkStore

    @EnvironmentObject private var library: RendererLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var thumbs: [UUID: UIImage] = [:]

    private var doc: RendererDocument? {
        library.documents.first { $0.id == documentID }
    }

    private var currentIndex: Int {
        guard let d = doc, !d.pages.isEmpty else { return 0 }
        return min(max(pageIndex, 0), d.pages.count - 1)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let d = doc, !d.pages.isEmpty {
                    ScrollView {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 96), spacing: 14)],
                            spacing: 16
                        ) {
                            ForEach(Array(d.pages.enumerated()), id: \.element.id) { idx, page in
                                Button {
                                    select(idx)
                                } label: {
                                    cell(idx: idx, page: page)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button {
                                        duplicatePage(at: idx)
                                    } label: {
                                        Label("复制页面", systemImage: "plus.square.on.square")
                                    }
                                    Button {
                                        movePage(at: idx, offset: -1)
                                    } label: {
                                        Label("前移", systemImage: "arrow.left")
                                    }
                                    .disabled(idx == 0)
                                    Button {
                                        movePage(at: idx, offset: 1)
                                    } label: {
                                        Label("后移", systemImage: "arrow.right")
                                    }
                                    .disabled(idx >= d.pages.count - 1)
                                    Divider()
                                    Button(role: .destructive) {
                                        deletePage(at: idx)
                                    } label: {
                                        Label("删除页面", systemImage: "trash")
                                    }
                                    .disabled(d.pages.count <= 1)
                                }
                            }
                        }
                        .padding(16)
                    }
                    .background(Color(UIColor.secondarySystemBackground))
                } else {
                    Text("没有页面")
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("页面 · \(doc?.pages.count ?? 0)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        addPage()
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
        }
        .onAppear { rebuildThumbs() }
        .onChange(of: doc?.pages) { _ in rebuildThumbs() }
    }

    @ViewBuilder
    private func cell(idx: Int, page: RendererPage) -> some View {
        let isCurrent = idx == currentIndex
        let ratio = RendererGeometry.logicalSize.width / RendererGeometry.logicalSize.height
        VStack(spacing: 5) {
            Group {
                if let img = thumbs[page.id] {
                    Image(uiImage: img)
                        .resizable()
                        .aspectRatio(ratio, contentMode: .fit)
                } else {
                    Color.white
                        .aspectRatio(ratio, contentMode: .fit)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(
                        isCurrent ? Color.accentColor : Color.secondary.opacity(0.3),
                        lineWidth: isCurrent ? 2.5 : 1
                    )
            )
            Text("第 \(idx + 1) 页")
                .font(.caption2)
                .foregroundColor(isCurrent ? .accentColor : .secondary)
        }
    }

    // MARK: - 缩略图

    private func rebuildThumbs() {
        guard let d = doc else {
            thumbs = [:]
            return
        }
        let size = RendererGeometry.logicalSize
        var out: [UUID: UIImage] = [:]
        for page in d.pages {
            if let cached = thumbs[page.id] {
                out[page.id] = cached
                continue
            }
            let drawing = store.load(pageID: page.id)
            out[page.id] = RendererThumbnail.make(
                drawing: drawing,
                paper: page.paper,
                logicalSize: size,
                width: 140
            )
        }
        thumbs = out
    }

    // MARK: - 操作

    private func select(_ idx: Int) {
        pageIndex = idx
        dismiss()
    }

    private func addPage() {
        guard var d = doc else { return }
        d.pages.append(RendererPage(paper: .ruled))
        d.modifiedAt = Date()
        library.update(d)
        pageIndex = d.pages.count - 1
        dismiss()
    }

    private func duplicatePage(at idx: Int) {
        guard var d = doc, d.pages.indices.contains(idx) else { return }
        let source = d.pages[idx]
        let copy = RendererPage(paper: source.paper)
        let drawing = store.load(pageID: source.id)
        store.save(drawing, pageID: copy.id)
        d.pages.insert(copy, at: idx + 1)
        d.modifiedAt = Date()
        library.update(d)
        pageIndex = idx + 1
        dismiss()
    }

    private func deletePage(at idx: Int) {
        guard var d = doc, d.pages.indices.contains(idx), d.pages.count > 1 else { return }
        let currentID = d.pages[currentIndex].id
        let removed = d.pages.remove(at: idx)
        store.remove(pageID: removed.id)
        if removed.id == currentID {
            pageIndex = min(idx, d.pages.count - 1)
        } else if let ni = d.pages.firstIndex(where: { $0.id == currentID }) {
            pageIndex = ni
        }
        d.modifiedAt = Date()
        library.update(d)
    }

    private func movePage(at idx: Int, offset: Int) {
        guard var d = doc, d.pages.indices.contains(idx) else { return }
        let target = idx + offset
        guard target >= 0, target < d.pages.count else { return }
        let currentID = d.pages[currentIndex].id
        let item = d.pages.remove(at: idx)
        d.pages.insert(item, at: target)
        if let ni = d.pages.firstIndex(where: { $0.id == currentID }) {
            pageIndex = ni
        }
        d.modifiedAt = Date()
        library.update(d)
    }
}
