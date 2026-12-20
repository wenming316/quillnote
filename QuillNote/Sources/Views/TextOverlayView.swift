import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 文字层：在画布上方叠加可拖动、可编辑的文字对象。
/// 用归一化坐标，跨尺寸稳定；纯 SwiftUI Text 渲染，规避 CoreGraphics 程序化绘制风险。
struct TextOverlayView: View {
    let pageID: UUID
    @ObservedObject var store: TextStore
    /// 是否处于文字模式（开启时文字可点按编辑/拖动；关闭时整层穿透）。
    var textMode: Bool
    /// 归一化坐标锚定到的文档版面矩形（相对本视图坐标系）。nil 表示铺满整个视图。
    /// v3.17：画布铺满可用区域后必须显式锚定文档版面，否则文字会相对导出错位。
    var contentFrame: CGRect? = nil
    let onRequestEdit: (TextAnnotation) -> Void

    var body: some View {
        GeometryReader { geo in
            let box = contentFrame ?? CGRect(origin: .zero, size: geo.size)
            let w = box.width
            let h = box.height
            let ox = box.minX
            let oy = box.minY
            ZStack(alignment: .topLeading) {
                ForEach(store.items(for: pageID)) { item in
                    let uiFont = font(for: item)
                    let color = Color(uiColor: UIColor(hex: item.colorHex) ?? .black)
                    let textW = max(60, w * CGFloat(item.width))
                    ZStack {
                        Text(item.text.isEmpty ? String(localized: "文字") : item.text)
                            .font(Font(uiFont))
                            .foregroundStyle(color)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(width: textW, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                    .position(
                        x: ox + CGFloat(item.x) * w,
                        y: oy + CGFloat(item.y) * h
                    )
                    .onTapGesture {
                        guard textMode else { return }
                        onRequestEdit(item)
                    }
                    .gesture(
                        DragGesture()
                            .onEnded { value in
                                guard textMode else { return }
                                var changed = item
                                changed.x = min(1, max(0, item.x + Double(value.translation.width / w)))
                                changed.y = min(1, max(0, item.y + Double(value.translation.height / h)))
                                store.update(changed)
                            }
                    )
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .allowsHitTesting(textMode)
        }
    }

    private func font(for item: TextAnnotation) -> UIFont {
        let size = CGFloat(max(8, min(96, item.fontSize)))
        if item.fontName == "system" { return UIFont.systemFont(ofSize: size) }
        return UIFont(name: item.fontName, size: size) ?? UIFont.systemFont(ofSize: size)
    }
}

/// 文字编辑器：输入内容 + 字号 + 字体（含自定义导入）+ 颜色；保存/删除。
struct TextEditorSheet: View {
    @EnvironmentObject var fontStore: FontStore
    @Environment(\.dismiss) private var dismiss

    @State var draft: TextAnnotation
    let isNew: Bool
    let onSave: (TextAnnotation) -> Void
    let onDelete: ((UUID) -> Void)?

    @State private var showingFontImporter = false
    @State private var importMessage: String?

    init(draft: TextAnnotation, isNew: Bool,
         onSave: @escaping (TextAnnotation) -> Void,
         onDelete: ((UUID) -> Void)?) {
        _draft = State(initialValue: draft)
        self.isNew = isNew
        self.onSave = onSave
        self.onDelete = onDelete
    }

    var body: some View {
        NavigationStack {
            Form {
                contentSection
                sizeSection
                fontSection
                colorSection
                previewSection
            }
            .navigationTitle(isNew ? String(localized: "添加文字") : String(localized: "编辑文字"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "取消")) { dismiss() }
                }
                ToolbarItemGroup(placement: .confirmationAction) {
                    if !isNew, let onDelete {
                        Button {
                            onDelete(draft.id)
                            dismiss()
                        } label: {
                            Image(systemName: "trash").foregroundStyle(.red)
                        }
                    }
                    Button(String(localized: "保存")) {
                        onSave(draft)
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $showingFontImporter) {
                DocumentPickerView(
                    onPick: { url in
                        if fontStore.importFont(from: url) != nil {
                            importMessage = String(localized: "字体已导入")
                        } else {
                            importMessage = String(localized: "字体导入失败，请确认是有效的 ttf/otf 文件")
                        }
                    },
                    onCancel: {},
                    types: [.data]
                )
            }
            .alert(String(localized: "字体"), isPresented: .init(
                get: { importMessage != nil },
                set: { if !$0 { importMessage = nil } }
            )) {
                Button(String(localized: "好"), role: .cancel) { importMessage = nil }
            } message: {
                Text(importMessage ?? "")
            }
        }
        .presentationDetents([.large])
    }

    @ViewBuilder
    private var contentSection: some View {
        Section(String(localized: "文字内容")) {
            TextEditor(text: $draft.text)
                .frame(minHeight: 90)
        }
    }

    @ViewBuilder
    private var sizeSection: some View {
        Section(String(localized: "字号")) {
            HStack {
                Text(String(localized: "大小")).font(.caption).foregroundStyle(.secondary)
                Slider(value: $draft.fontSize, in: 10...72, step: 1)
                Text("\(Int(draft.fontSize))").monospacedDigit().frame(width: 34)
            }
        }
    }

    @ViewBuilder
    private var fontSection: some View {
        Section(String(localized: "字体")) {
            Picker(String(localized: "字体"), selection: $draft.fontName) {
                ForEach(fontStore.allOptions) { opt in
                    Text(opt.displayName).tag(opt.name)
                }
            }
            Button {
                showingFontImporter = true
            } label: {
                Label(String(localized: "导入自定义字体（ttf/otf）"), systemImage: "square.and.arrow.down")
            }
            if !fontStore.imported.isEmpty {
                Menu {
                    ForEach(fontStore.imported) { f in
                        Button(role: .destructive) {
                            fontStore.removeFont(f)
                            if draft.fontName == f.postScriptName { draft.fontName = "system" }
                        } label: {
                            Label(String(format: String(localized: "删除字体 %@"), f.displayName),
                                  systemImage: "trash")
                        }
                    }
                } label: {
                    Text(String(localized: "管理已导入字体")).font(.caption)
                }
            }
        }
    }

    @ViewBuilder
    private var colorSection: some View {
        Section(String(localized: "颜色")) {
            HStack(spacing: 12) {
                ForEach(InkPalette.colors) { item in
                    Button {
                        draft.colorHex = item.hex
                    } label: {
                        Circle()
                            .fill(Color(uiColor: UIColor(hex: item.hex) ?? .black))
                            .frame(width: 24, height: 24)
                            .overlay(
                                Circle().stroke(draft.colorHex == item.hex ? Color.primary : Color.clear,
                                                lineWidth: 2).padding(-3)
                            )
                    }
                    .accessibilityLabel(item.name)
                }
            }
        }
    }

    @ViewBuilder
    private var previewSection: some View {
        Section(String(localized: "预览")) {
            Text(draft.text.isEmpty ? String(localized: "文字") : draft.text)
                .font(Font(uiFont))
                .foregroundStyle(Color(uiColor: UIColor(hex: draft.colorHex) ?? .black))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
        }
    }

    private var uiFont: UIFont {
        let size = CGFloat(max(8, min(96, draft.fontSize)))
        if draft.fontName == "system" { return UIFont.systemFont(ofSize: size) }
        return UIFont(name: draft.fontName, size: size) ?? UIFont.systemFont(ofSize: size)
    }
}
