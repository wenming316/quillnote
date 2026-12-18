import SwiftUI
import PencilKit

/// 底部笔架工具栏：一排真实笔迹效果的笔 + 颜色圆环 + 加号 + 手形/橡皮/撤销/重做。
/// 移植自 owluna-notes 的 ToolTray 形态，适配羽笔记的 PencilKit 架构。
struct InkToolbar: View {
    @Binding var config: PenConfig
    let canUndo: Bool
    let canRedo: Bool
    let onUndo: () -> Void
    let onRedo: () -> Void
    let onClear: () -> Void

    @ObservedObject var shelf: PenShelf
    /// 正在设置的笔（点击笔迹样本或长按进入）。
    @State private var editingPenID: UUID?
    /// 颜色盘是否展开。
    @State private var showColorDisk = false

    private var selectedID: UUID { config.selectedPenID }
    private var currentPen: PenPreset? { shelf.pen(id: selectedID) ?? shelf.pens.first }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                // 手持工具：手形 / 橡皮
                toolChip(icon: "hand.raised", label: String(localized: "手形"),
                         active: config.mode == .hand) {
                    config.mode = .hand
                    config.kind = .hand
                }
                toolChip(icon: "eraser", label: String(localized: "橡皮"),
                         active: config.mode == .eraser) {
                    config.mode = .eraser
                    config.kind = .eraser
                }

                Divider().frame(height: 30)

                // 每支笔：真实笔迹样本
                ForEach(shelf.pens) { pen in
                    PenSampleView(pen: pen, selected: config.mode == .pen && selectedID == pen.id,
                                  onSelect: {
                                      config.mode = .pen
                                      config.kind = .pen
                                      config.selectedPenID = pen.id
                                  }, onLongPress: {
                                      editingPenID = pen.id
                                  })
                }

                // 加号：复制当前笔，生成一支新笔并进入设置
                if shelf.pens.count < PenShelf.limit {
                    Button {
                        if let newID = shelf.duplicate(currentPen?.id ?? shelf.pens[0].id) {
                            config.mode = .pen
                            config.kind = .pen
                            config.selectedPenID = newID
                            editingPenID = newID
                        }
                    } label: {
                        VStack(spacing: 2) {
                            Image(systemName: "plus.circle").font(.system(size: 24))
                            Text(String(localized: "新笔")).font(.system(size: 9))
                        }
                        .foregroundStyle(.secondary)
                        .frame(width: 60, height: 58)
                    }
                    .buttonStyle(.plain)
                }

                Divider().frame(height: 30)

                // 颜色圆环：展开当前笔的颜色盘
                Button { showColorDisk = true } label: {
                    ZStack {
                        Circle()
                            .stroke(AngularGradient(
                                colors: [.red, .orange, .yellow, .green, .blue, .purple, .pink, .red],
                                center: .center), lineWidth: 5)
                            .frame(width: 28, height: 28)
                        Circle().fill(currentPen?.uiColor ?? .black).frame(width: 18, height: 18)
                    }
                    .frame(width: 48, height: 58)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "颜色"))

                // 撤销 / 重做 / 清空
                HStack(spacing: 4) {
                    Button(action: onUndo) {
                        Image(systemName: "arrow.uturn.backward").font(.system(size: 18))
                    }
                    .disabled(!canUndo)
                    Button(action: onRedo) {
                        Image(systemName: "arrow.uturn.forward").font(.system(size: 18))
                    }
                    .disabled(!canRedo)
                    Button(action: onClear) {
                        Image(systemName: "trash").font(.system(size: 18)).foregroundStyle(.red)
                    }
                    .padding(.horizontal, 2)
                }
            }
            .padding(.horizontal, 10)
        }
        .padding(.vertical, 6)
        .background(.regularMaterial)
        .sheet(item: Binding(
            get: { editingPenID.flatMap { id in shelf.pen(id: id).map { IdentifiablePen(pen: $0) } } },
            set: { editingPenID = $0?.id }
        )) { wrapper in
            PenSettingsSheet(pen: wrapper.pen, shelf: shelf)
        }
        .sheet(isPresented: $showColorDisk) {
            if let pen = currentPen {
                ColorDiskSheet(pen: pen, shelf: shelf)
            }
        }
    }

    private func toolChip(icon: String, label: String, active: Bool,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon).font(.system(size: 20, weight: .medium))
                Text(label).font(.system(size: 9)).lineLimit(1)
            }
            .foregroundStyle(active ? Color.accentColor : Color.primary)
            .frame(width: 50, height: 58)
            .background(active ? Color.accentColor.opacity(0.16) : Color.clear)
            .cornerRadius(8)
        }
        .buttonStyle(.plain)
    }
}

/// 用于 sheet(item:) 的可识别包装。
private struct IdentifiablePen: Identifiable {
    let pen: PenPreset
    var id: UUID { pen.id }
}

// MARK: - 笔设置面板

/// 点击/长按笔后弹出：切换笔型、调颜色、调粗细、调透明度、删除。
struct PenSettingsSheet: View {
    let pen: PenPreset
    @ObservedObject var shelf: PenShelf
    @Environment(\.dismiss) private var dismiss

    private var boundPen: PenPreset { shelf.pen(id: pen.id) ?? pen }

    var body: some View {
        NavigationStack {
            Form {
                Section(String(localized: "笔尖样式")) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 12) {
                        ForEach(InkKind.availableCases) { kind in
                            Button {
                                var p = boundPen
                                p.ink = kind
                                p.width = Double(kind.defaultWidth)
                                shelf.update(p)
                            } label: {
                                VStack(spacing: 4) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 6).fill(Color(.systemBackground))
                                        if let sample = InkSample.image(of: kind, breadth: 0.4) {
                                            Image(uiImage: sample).renderingMode(.template)
                                                .resizable().scaledToFit()
                                                .frame(height: 26)
                                                .foregroundStyle(boundPen.uiColor)
                                        } else {
                                            Image(systemName: kind.symbol).font(.system(size: 20))
                                                .foregroundStyle(boundPen.uiColor)
                                        }
                                    }
                                    .frame(height: 34).padding(4)
                                    .background(boundPen.ink == kind ? Color.accentColor.opacity(0.18) : Color.clear)
                                    .cornerRadius(6)
                                    Text(kind.displayName).font(.caption2)
                                        .foregroundStyle(boundPen.ink == kind ? Color.accentColor : Color.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section(String(localized: "颜色")) {
                    ColorDisk(onPick: { tint in
                        var p = boundPen
                        p.setTint(tint)
                        shelf.update(p)
                    }, currentTint: { boundPen.tint })
                }

                Section {
                    VStack(alignment: .leading) {
                        HStack {
                            Text(String(localized: "粗细")).font(.subheadline)
                            Spacer()
                            Text(String(format: "%.1f pt", boundPen.clampedWidth))
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Slider(value: Binding(
                            get: { boundPen.width },
                            set: { var p = boundPen; p.width = $0; shelf.update(p) }
                        ), in: 0.5...40, step: 0.5)
                    }
                    VStack(alignment: .leading) {
                        HStack {
                            Text(String(localized: "透明度")).font(.subheadline)
                            Spacer()
                            Text(boundPen.opacityName)
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Slider(value: Binding(
                            get: { boundPen.opacity },
                            set: { var p = boundPen; p.opacity = $0; shelf.update(p) }
                        ), in: 0.1...1, step: 0.05)
                    }
                } header: {
                    Text(String(localized: "笔迹"))
                }

                Section {
                    Button(role: .destructive) {
                        shelf.remove(pen.id)
                        dismiss()
                    } label: {
                        Label(String(localized: "删除这支笔"), systemImage: "trash")
                    }
                    .disabled(shelf.pens.count <= 1)
                }
            }
            .navigationTitle(boundPen.ink.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "完成")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - 颜色盘

/// 颜色圆环 sheet：展开当前笔的调色板 + 透明度。
struct ColorDiskSheet: View {
    let pen: PenPreset
    @ObservedObject var shelf: PenShelf
    @Environment(\.dismiss) private var dismiss

    private var boundPen: PenPreset { shelf.pen(id: pen.id) ?? pen }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text(String(localized: "选择颜色")).font(.headline)
                ColorDisk(onPick: { tint in
                    var p = boundPen
                    p.setTint(tint)
                    shelf.update(p)
                }, currentTint: { boundPen.tint })
                HStack {
                    Text(String(localized: "透明度")).font(.subheadline)
                    Spacer()
                    Text(boundPen.opacityName).font(.caption).foregroundStyle(.secondary)
                }
                Slider(value: Binding(
                    get: { boundPen.opacity },
                    set: { var p = boundPen; p.opacity = $0; shelf.update(p) }
                ), in: 0.1...1, step: 0.05)
                Spacer()
            }
            .padding()
            .navigationTitle(pen.ink.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "完成")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

/// 可复用的颜色网格：选中项描边高亮。
struct ColorDisk: View {
    let onPick: (UInt32) -> Void
    let currentTint: () -> UInt32

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 6)

    var body: some View {
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(PenShelf.palette, id: \.self) { tint in
                Button { onPick(tint) } label: {
                    Circle()
                        .fill(color(for: tint))
                        .frame(width: 32, height: 32)
                        .overlay {
                            Circle().strokeBorder(
                                (tint | 0xFF) == (currentTint() | 0xFF) ? Color.accentColor : Color.primary.opacity(0.25),
                                lineWidth: (tint | 0xFF) == (currentTint() | 0xFF) ? 2.5 : 1
                            )
                        }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func color(for tint: UInt32) -> Color {
        Color(uiColor: UIColor(red: CGFloat(tint >> 24 & 0xFF) / 255,
                               green: CGFloat(tint >> 16 & 0xFF) / 255,
                               blue: CGFloat(tint >> 8 & 0xFF) / 255,
                               alpha: 1))
    }
}
