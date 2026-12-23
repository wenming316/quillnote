import SwiftUI

/// 模板库：内置 + 自定义模板的网格选择；可新建/删除自定义模板。
/// 选中任一模板后通过 onSelect 回传，供新建笔记本或改外观使用。
struct TemplateGalleryView: View {
    @EnvironmentObject var templates: TemplateStore
    @Environment(\.dismiss) private var dismiss
    let onSelect: (NotebookTemplate) -> Void

    @State private var showingEditor = false

    private let columns = [GridItem(.adaptive(minimum: 120), spacing: 16)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 20) {
                    ForEach(templates.allTemplates) { tpl in
                        TemplateCard(template: tpl) {
                            self.onSelect(tpl)
                            self.dismiss()
                        }
                        .contextMenu {
                            if !tpl.builtin {
                                Button(role: .destructive) {
                                    self.templates.deleteCustom(id: tpl.id)
                                } label: {
                                    Label(String(localized: "删除模板"), systemImage: "trash")
                                }
                            }
                        }
                    }
                }
                .padding()
            }
            .navigationTitle(String(localized: "选择模板"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(String(localized: "取消")) { self.dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        self.showingEditor = true
                    } label: {
                        Label(String(localized: "自定义"), systemImage: "plus")
                    }
                }
            }
            .sheet(isPresented: $showingEditor) {
                TemplateEditorView { saved in
                    self.onSelect(saved)
                    self.dismiss()
                }
                .environmentObject(self.templates)
            }
        }
        .presentationDetents([.large])
    }
}

/// 单个模板卡片：封面预览 + 名称 + 正文纸型。
private struct TemplateCard: View {
    let template: NotebookTemplate
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                CoverTemplateView(cover: template.cover, palette: template.palette,
                                  title: template.name, showsTitle: false)
                    .aspectRatio(3 / 4, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.gray.opacity(0.25), lineWidth: 0.8)
                    )
                Text(template.name)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .foregroundStyle(.primary)
                Text(template.pageStyle.displayName)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
    }
}

/// 自定义模板编辑器：选封面样式 / 配色 / 正文纸型并命名，保存为自定义模板。
struct TemplateEditorView: View {
    @EnvironmentObject var templates: TemplateStore
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var cover = CoverTemplate.classic.rawValue
    @State private var palette = CoverPalette.navy.rawValue
    @State private var page = PageTemplate.lined.rawValue
    @State private var paperSize: PaperSize = .a4
    @State private var gridSpacing: Double = 40
    @State private var lineSpacing: Double = 44

    let onSave: (NotebookTemplate) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section(String(localized: "预览")) {
                    HStack(spacing: 16) {
                        CoverTemplateView(cover: cover, palette: palette,
                                          title: name, showsTitle: true)
                            .frame(width: 84, height: 112)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 6) {
                            Text(name.isEmpty ? String(localized: "未命名模板") : name)
                                .font(.subheadline.weight(.semibold))
                            Text("\(CoverTemplate(rawValue: cover)?.displayName ?? "") · \(CoverPalette(rawValue: palette)?.displayName ?? "")")
                                .font(.caption).foregroundStyle(.secondary)
                            Text(String(format: String(localized: "正文：%@"),
                                        PageTemplate(rawValue: page)?.displayName ?? ""))
                                .font(.caption).foregroundStyle(.secondary)
                            MiniPaperPreview(template: page)
                                .frame(width: 72, height: 44)
                                .background(Color.white)
                                .border(Color.gray.opacity(0.3))
                        }
                    }
                }

                Section(String(localized: "模板名称")) {
                    TextField(String(localized: "例如：我的读书笔记"), text: $name)
                }

                Section(String(localized: "封面样式")) {
                   LazyVGrid(columns: [GridItem(.adaptive(minimum: 72))], spacing: 12) {
                        ForEach(CoverTemplate.allCases) { item in
                            Button {
                                self.cover = item.rawValue
                            } label: {
                                VStack(spacing: 4) {
                                    CoverTemplateView(cover: item.rawValue, palette: self.palette,
                                                      title: "", showsTitle: false)
                                        .aspectRatio(3 / 4, contentMode: .fit)
                                        .clipShape(RoundedRectangle(cornerRadius: 5))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 5)
                                                .stroke(self.cover == item.rawValue ? Color.accentColor : Color.clear,
                                                        lineWidth: 2.5)
                                        )
                                    Text(item.displayName)
                                        .font(.caption2)
                                        .foregroundStyle(self.cover == item.rawValue ? Color.accentColor : .secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Section(String(localized: "封面配色")) {
                    HStack(spacing: 14) {
                        ForEach(CoverPalette.allCases) { item in
                            Button {
                                self.palette = item.rawValue
                            } label: {
                                VStack(spacing: 3) {
                                    Circle()
                                        .fill(LinearGradient(colors: [item.base, item.deep],
                                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                                        .frame(width: 30, height: 30)
                                        .overlay(
                                            Circle()
                                                .stroke(self.palette == item.rawValue ? Color.accentColor : Color.clear,
                                                        lineWidth: 2.5)
                                        )
                                    Text(item.displayName)
                                        .font(.caption2)
                                        .foregroundStyle(self.palette == item.rawValue ? Color.accentColor : .secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Section(String(localized: "正文纸型")) {
                    Picker(String(localized: "纸型"), selection: $page) {
                        ForEach(PageTemplate.allCases) { item in
                            Text(item.displayName).tag(item.rawValue)
                        }
                    }
                }

                Section(String(localized: "版式与间距")) {
                    Picker(String(localized: "纸张尺寸"), selection: $paperSize) {
                        ForEach(PaperSize.allCases) { size in
                            Text(size.displayName).tag(size)
                        }
                    }
                    HStack {
                        Text(String(localized: "方格/点阵")).font(.caption).foregroundStyle(.secondary)
                        Slider(value: $gridSpacing, in: 16...80, step: 2)
                        Text("\(Int(gridSpacing))").monospacedDigit().frame(width: 32)
                    }
                    HStack {
                        Text(String(localized: "横格/行距")).font(.caption).foregroundStyle(.secondary)
                        Slider(value: $lineSpacing, in: 20...100, step: 2)
                        Text("\(Int(lineSpacing))").monospacedDigit().frame(width: 32)
                    }
                }
            }
            .navigationTitle(String(localized: "自定义模板"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "取消")) { self.dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "保存并使用")) { self.save() }
                }
            }
        }
        .presentationDetents([.large])
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? String(localized: "自定义模板") : trimmed
        let saved = templates.add(name: finalName, cover: cover, palette: palette, page: page,
                                  paperSize: paperSize.rawValue,
                                  gridSpacing: Int(gridSpacing), lineSpacing: Int(lineSpacing))
        onSave(saved)
        dismiss()
    }
}

/// 正文纸型微缩预览（自定义模板编辑页用）。
private struct MiniPaperPreview: View {
    let template: String
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width; let h = geo.size.height
            Path { path in
                switch template {
                case "lined":
                    var y: CGFloat = 9
                    while y < h { path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: w, y: y)); y += 9 }
                case "grid":
                    var x: CGFloat = 0
                    while x <= w { path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: h)); x += 9 }
                    var y: CGFloat = 0
                    while y <= h { path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: w, y: y)); y += 9 }
                case "dots":
                    var y: CGFloat = 7
                    while y < h {
                        var x: CGFloat = 7
                        while x < w { path.addEllipse(in: CGRect(x: x, y: y, width: 1.6, height: 1.6)); x += 9 }
                        y += 9
                    }
                case "music":
                    for i in 0..<5 { let y = CGFloat(i) * 5 + 6; path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: w, y: y)) }
                case "agenda":
                    var y: CGFloat = 10
                    while y < h { path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: w, y: y)); y += 10 }
                    path.move(to: CGPoint(x: w * 0.28, y: 0)); path.addLine(to: CGPoint(x: w * 0.28, y: h))
                default: break
                }
            }
            .stroke(Color.gray.opacity(0.5), lineWidth: 0.8)
        }
    }
}
