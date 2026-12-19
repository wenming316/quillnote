import SwiftUI

/// 版本历史页：点击界面上的版本号进入，列出各历史版本新增的主要功能与变化。
/// 数据源见 ReleaseHistory（AppVersion.swift）。
struct VersionHistoryView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                // 应用与当前版本信息。
                Section {
                    HStack(spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12)
                                .fill(Color.accentColor)
                            Image(systemName: "square.and.pencil")
                                .font(.title2)
                                .foregroundStyle(.white)
                        }
                        .frame(width: 52, height: 52)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("羽笔记 QuillNote").font(.headline)
                            Text(String(format: String(localized: "当前版本 %@"), AppVersion.display))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                // 各版本更新内容（从新到旧）。
                ForEach(ReleaseHistory.items) { release in
                    Section {
                        ForEach(release.highlights, id: \.self) { text in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(Color.accentColor)
                                Text(text)
                                    .font(.subheadline)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.vertical, 2)
                        }
                    } header: {
                        HStack(spacing: 8) {
                            Text("v\(release.version)")
                            if release.version == AppVersion.number {
                                Text(String(localized: "当前"))
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                }
            }
            .navigationTitle(String(localized: "版本历史"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "完成")) { self.dismiss() }
                }
            }
        }
    }
}
