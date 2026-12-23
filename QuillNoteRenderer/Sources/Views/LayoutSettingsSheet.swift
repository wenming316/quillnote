import SwiftUI

/// 版式设置：纸张尺寸（A3/A4/A5/B5/Letter/Legal）+ 网格间距 + 横格间距。
struct LayoutSettingsSheet: View {
    let notebook: Notebook
    let onApply: (PaperSize, Int, Int) -> Void

    @State private var paperSize: PaperSize
    @State private var gridSpacing: Double
    @State private var lineSpacing: Double
    @Environment(\.dismiss) private var dismiss

    init(notebook: Notebook, onApply: @escaping (PaperSize, Int, Int) -> Void) {
        self.notebook = notebook
        self.onApply = onApply
        _paperSize = State(initialValue: PaperSize(rawValue: notebook.paperSize) ?? .a4)
        _gridSpacing = State(initialValue: Double(notebook.gridSpacing))
        _lineSpacing = State(initialValue: Double(notebook.lineSpacing))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(String(localized: "纸张尺寸")) {
                    Picker(String(localized: "尺寸"), selection: $paperSize) {
                        ForEach(PaperSize.allCases) { size in
                            Text(size.displayName).tag(size)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text(String(format: String(localized: "导出 PDF 尺寸：%.0f × %.0f pt"),
                                paperSize.pointSize.width, paperSize.pointSize.height))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section(String(localized: "方格 / 点阵间距")) {
                    HStack {
                        Text(String(localized: "大小")).font(.caption).foregroundStyle(.secondary)
                        Slider(value: $gridSpacing, in: 16...80, step: 2)
                        Text("\(Int(gridSpacing))").monospacedDigit().frame(width: 34)
                    }
                    Text(String(localized: "对「方格」「点阵」纸型生效，数值越小格越密。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section(String(localized: "横格 / 行距")) {
                    HStack {
                        Text(String(localized: "间距")).font(.caption).foregroundStyle(.secondary)
                        Slider(value: $lineSpacing, in: 20...100, step: 2)
                        Text("\(Int(lineSpacing))").monospacedDigit().frame(width: 34)
                    }
                    Text(String(localized: "对「横线」「日程」「五线谱」纸型生效。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section(String(localized: "预览")) {
                    PaperBackground(template: notebook.pageTemplate,
                                    gridSpacing: CGFloat(gridSpacing),
                                    lineSpacing: CGFloat(lineSpacing),
                                    musicSpacing: CGFloat(lineSpacing) / 4)
                        .frame(height: 140)
                        .background(Color.white)
                        .border(Color.gray.opacity(0.3))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
            .navigationTitle(String(localized: "版式与间距"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "取消")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "应用")) {
                        onApply(paperSize, Int(gridSpacing), Int(lineSpacing))
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
