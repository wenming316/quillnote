import SwiftUI

/// 回收站路由，用于 NavigationStack 的 navigationDestination，避免与笔记本 UUID 冲突。
enum LibraryRoute: Hashable {
    case trash
    case backup
}

/// 回收站：列出软删除的笔记本，支持恢复、彻底删除、清空。
struct TrashView: View {
    @EnvironmentObject var library: LibraryStore
    @State private var confirmEmpty = false
    @State private var pendingDelete: Notebook?

    var body: some View {
        Group {
            if library.trashedNotebooks.isEmpty {
                VStack(spacing: 16) {
                    Image(systemName: "trash")
                        .font(.system(size: 56))
                        .foregroundStyle(.secondary)
                    Text(String(localized: "回收站是空的"))
                        .font(.title3.weight(.semibold))
                    Text(String(localized: "删除的笔记本会先放在这里"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding()
            } else {
                List {
                    ForEach(library.trashedNotebooks) { note in
                        TrashRow(note: note) {
                            pendingDelete = note
                        }
                    }
                    .onDelete { offsets in
                        // 滑动删除 = 彻底删除；逐条取快照，避免索引偏移。
                        let items = library.trashedNotebooks
                        for i in offsets.sorted(by: >) where i < items.count {
                            library.deletePermanently(items[i].id)
                        }
                    }
                }
            }
        }
        .navigationTitle(String(localized: "回收站"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(String(localized: "清空")) {
                    confirmEmpty = true
                }
                .disabled(library.trashedNotebooks.isEmpty)
            }
        }
        .alert(String(localized: "清空回收站"), isPresented: $confirmEmpty) {
            Button(String(localized: "取消"), role: .cancel) {}
            Button(String(localized: "清空"), role: .destructive) {
                library.emptyTrash()
            }
        } message: {
            Text(String(localized: "将永久删除回收站中的所有笔记本，无法恢复。"))
        }
        .alert(String(localized: "彻底删除"), isPresented: .init(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        )) {
            Button(String(localized: "取消"), role: .cancel) { pendingDelete = nil }
            Button(String(localized: "删除"), role: .destructive) {
                if let note = pendingDelete { library.deletePermanently(note.id) }
                pendingDelete = nil
            }
        } message: {
            Text(String(localized: "此笔记本将被永久删除，无法恢复。"))
        }
    }
}

/// 回收站单行：标题 + 删除日期 + 恢复按钮 + 彻底删除按钮。
private struct TrashRow: View {
    let note: Notebook
    let onDelete: () -> Void
    @EnvironmentObject var library: LibraryStore

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "book.closed")
                .font(.title2)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(note.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                if let deletedAt = note.deletedAt {
                    Text(deletedAt, style: .date)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button(String(localized: "恢复")) {
                library.restore(note.id)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            Button {
                onDelete()
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 4)
    }
}
