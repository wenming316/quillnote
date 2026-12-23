import SwiftUI

/// 书架（新工程）：新建/删除笔记，点击进入编辑器。
struct RendererLibraryView: View {
    @EnvironmentObject private var library: RendererLibrary
    @State private var path = NavigationPath()
    @State private var showNewDocAlert = false
    @State private var newTitle = ""

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    if library.documents.isEmpty {
                        Text("还没有笔记，点右上角「+」新建。")
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(library.documents) { doc in
                            Button {
                                path.append(doc.id)
                            } label: {
                                row(doc)
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    library.delete(doc)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                } header: {
                    Text("笔记")
                } footer: {
                    Text("渲染层新架构：笔迹永远以页面点坐标保存（零改写）；缩放由整个页面视图等比变换承担，坐标与线宽同比缩放。")
                        .font(.caption)
                }
            }
            .navigationTitle("羽笔记 · 渲染层")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        newTitle = ""
                        showNewDocAlert = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .alert("新建笔记", isPresented: $showNewDocAlert) {
                TextField("笔记名称", text: $newTitle)
                Button("取消", role: .cancel) {}
                Button("创建") {
                    let doc = library.createDocument(title: newTitle)
                    path.append(doc.id)
                }
            }
            .navigationDestination(for: UUID.self) { id in
                RendererEditorView(documentID: id)
            }
        }
    }

    private func row(_ doc: RendererDocument) -> some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.accentColor.opacity(0.12))
                .frame(width: 44, height: 56)
                .overlay(
                    Image(systemName: "doc.richtext")
                        .foregroundColor(.accentColor)
                )
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(doc.title)
                        .font(.headline)
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    if doc.isDemo {
                        Text("示例")
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                            .foregroundColor(.accentColor)
                    }
                }
                Text("\(doc.pages.count) 页 · \(doc.modifiedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .contentShape(Rectangle())
    }
}
