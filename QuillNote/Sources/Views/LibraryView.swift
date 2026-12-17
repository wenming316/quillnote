import SwiftUI
import UniformTypeIdentifiers

/// 书架：显示所有未删除的笔记本，支持新建、导入文档、进入、删除。
struct LibraryView: View {
    @EnvironmentObject var library: LibraryStore
    @State private var showingNewSheet = false
    @State private var showingDocumentImporter = false
    @State private var path = NavigationPath()
    @State private var importMessage: String?

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if library.activeNotebooks.isEmpty {
                    emptyState
                } else {
                    notebookGrid
                }
            }
            .navigationDestination(for: UUID.self) { id in
                if library.notebook(with: id) != nil {
                    EditorView(notebookID: id)
                }
            }
            .navigationDestination(for: LibraryRoute.self) { route in
                switch route {
                case .trash:
                    TrashView()
                case .backup:
                    BackupView()
                }
            }
            .navigationTitle(String(localized: "我的笔记"))
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button {
                        path.append(LibraryRoute.backup)
                    } label: {
                        Image(systemName: "externaldrive")
                    }
                    .accessibilityLabel(String(localized: "备份与恢复"))

                    Button {
                        path.append(LibraryRoute.trash)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel(String(localized: "回收站"))

                    Button {
                        showingDocumentImporter = true
                    } label: {
                        Image(systemName: "doc.badge.plus")
                    }
                    .accessibilityLabel(String(localized: "导入文档"))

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
            .sheet(isPresented: $showingDocumentImporter) {
                DocumentPickerView(
                    onPick: { url in
                        let ext = url.pathExtension.lowercased()
                        guard EditorView.supportedDocumentExts.contains(ext) else {
                            importMessage = String(
                                format: String(localized: "暂不支持格式 %@"),
                                ext.isEmpty ? "—" : ext
                            )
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
            .alert(String(localized: "导入"), isPresented: .init(
                get: { importMessage != nil },
                set: { if !$0 { importMessage = nil } }
            )) {
                Button(String(localized: "好"), role: .cancel) { importMessage = nil }
            } message: {
                Text(importMessage ?? "")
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
