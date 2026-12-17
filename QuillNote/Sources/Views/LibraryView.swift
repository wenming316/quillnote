import SwiftUI

/// 书架：显示所有未删除的笔记本，支持新建、进入、删除。
struct LibraryView: View {
    @EnvironmentObject var library: LibraryStore
    @State private var showingNewSheet = false

    var body: some View {
        NavigationStack {
            Group {
                if library.activeNotebooks.isEmpty {
                    emptyState
                } else {
                    notebookGrid
                }
            }
            .navigationTitle(String(localized: "我的笔记"))
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showingNewSheet = true
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .accessibilityLabel(String(localized: "新建笔记"))
                }
            }
            .sheet(isPresented: $showingNewSheet) {
                NewNotebookSheet()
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
            Button(String(localized: "新建笔记本")) {
                showingNewSheet = true
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
    }

    private var notebookGrid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 16) {
                ForEach(library.activeNotebooks) { note in
                    NavigationLink(value: note.id) {
                        NotebookCard(note: note)
                    }
                }
            }
            .padding()
        }
        .navigationDestination(for: UUID.self) { id in
            if let note = library.notebook(with: id) {
                EditorPlaceholder(notebook: note)
            }
        }
    }
}

/// 笔记本卡片。
private struct NotebookCard: View {
    let note: Notebook
    @EnvironmentObject var library: LibraryStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.accentColor.opacity(0.15))
                Image(systemName: "book.closed.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(Color.accentColor)
            }
            .frame(height: 130)

            Text(note.title)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
            Text(note.modifiedAt, style: .date)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .contextMenu {
            Button(role: .destructive) {
                library.moveToTrash(note.id)
            } label: {
                Label(String(localized: "删除"), systemImage: "trash")
            }
        }
    }
}

/// 新建笔记弹窗。
private struct NewNotebookSheet: View {
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""

    var body: some View {
        NavigationStack {
            Form {
                Section(String(localized: "名称")) {
                    TextField(String(localized: "笔记本名称"), text: $title)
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
                        _ = library.createNotebook(title: title)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

/// 编辑器占位（下一阶段替换为 PencilKit 画布）。
struct EditorPlaceholder: View {
    let notebook: Notebook
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "pencil.and.outline")
                .font(.system(size: 50))
                .foregroundStyle(.secondary)
            Text(notebook.title)
                .font(.title2.weight(.semibold))
            Text(String(localized: "手写编辑区将在下一步接入"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .navigationTitle(notebook.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
