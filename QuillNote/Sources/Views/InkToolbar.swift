import SwiftUI
import PencilKit

/// 手写工具栏：笔种类、颜色、粗细、撤销/重做、清屏。
struct InkToolbar: View {
    @Binding var config: PenConfig
    let canUndo: Bool
    let canRedo: Bool
    let onUndo: () -> Void
    let onRedo: () -> Void
    let onClear: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            // 第一行：笔种类 + 操作
            HStack(spacing: 14) {
                ForEach(PenConfig.Kind.allCases) { kind in
                    Button {
                        config.kind = kind
                    } label: {
                        Image(systemName: kind.symbol)
                            .font(.system(size: 18, weight: .medium))
                            .frame(width: 38, height: 34)
                            .background(config.kind == kind ? Color.accentColor.opacity(0.18) : Color.clear)
                            .foregroundStyle(config.kind == kind ? Color.accentColor : Color.primary)
                            .cornerRadius(8)
                    }
                    .accessibilityLabel(kind.displayName)
                }

                Spacer().frame(width: 2)

                Button(action: onUndo) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 18))
                }
                .disabled(!canUndo)
                .accessibilityLabel(String(localized: "撤销"))

                Button(action: onRedo) {
                    Image(systemName: "arrow.uturn.forward")
                        .font(.system(size: 18))
                }
                .disabled(!canRedo)
                .accessibilityLabel(String(localized: "重做"))

                Button(action: onClear) {
                    Image(systemName: "trash")
                        .font(.system(size: 18))
                        .foregroundStyle(.red)
                }
                .accessibilityLabel(String(localized: "清空本页"))
            }

            // 第二行：颜色 + 粗细（仅书写类工具显示）
            if config.kind != .eraser && config.kind != .lasso {
                HStack(spacing: 12) {
                    ForEach(InkPalette.colors) { item in
                        Button {
                            config.colorHex = item.hex
                        } label: {
                            Circle()
                                .fill(Color(uiColor: UIColor(hex: item.hex) ?? .black))
                                .frame(width: 22, height: 22)
                                .overlay(
                                    Circle()
                                        .stroke(config.colorHex == item.hex ? Color.primary : Color.clear, lineWidth: 2)
                                        .padding(-3)
                                )
                        }
                        .accessibilityLabel(item.name)
                    }

                    Divider().frame(height: 24)

                    ForEach(InkPalette.widths, id: \.self) { width in
                        Button {
                            config.width = width
                        } label: {
                            Circle()
                                .fill(Color.primary)
                                .frame(width: width + 6, height: width + 6)
                                .overlay(
                                    Circle()
                                        .stroke(config.width == width ? Color.accentColor : Color.clear, lineWidth: 2)
                                        .padding(-2)
                                )
                        }
                        .frame(width: 28)
                        .accessibilityLabel(String(localized: "粗细"))
                    }
                }
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 14)
        .background(.regularMaterial)
    }
}
