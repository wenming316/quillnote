import SwiftUI
import PencilKit

/// 手写工具栏：笔种类、笔锋、压感、颜色、粗细、撤销/重做、清屏。
struct InkToolbar: View {
    @Binding var config: PenConfig
    let canUndo: Bool
    let canRedo: Bool
    let onUndo: () -> Void
    let onRedo: () -> Void
    let onClear: () -> Void

    var body: some View {
        // 高度自适应内容：手形/橡皮模式仅一行图标时不再留大片空白，
        // 书写模式三行也按实际内容撑开；canvas（GeometryReader）随之占满剩余空间。
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 6) {
                // 第一行：笔种类 + 操作
                HStack(spacing: 12) {
                    ForEach(PenConfig.Kind.allCases) { kind in
                        Button {
                            self.config.kind = kind
                        } label: {
                            Image(systemName: kind.symbol)
                                .font(.system(size: 18, weight: .medium))
                                .frame(width: 38, height: 34)
                                .background(self.config.kind == kind ? Color.accentColor.opacity(0.18) : Color.clear)
                                .foregroundStyle(self.config.kind == kind ? Color.accentColor : Color.primary)
                                .cornerRadius(8)
                        }
                        .accessibilityLabel(kind.displayName)
                    }

                    Divider().frame(height: 26)

                    Button(action: self.onUndo) {
                        Image(systemName: "arrow.uturn.backward").font(.system(size: 18))
                    }
                    .disabled(!self.canUndo)
                    .accessibilityLabel(String(localized: "撤销"))

                    Button(action: self.onRedo) {
                        Image(systemName: "arrow.uturn.forward").font(.system(size: 18))
                    }
                    .disabled(!self.canRedo)
                    .accessibilityLabel(String(localized: "重做"))

                    Button(action: self.onClear) {
                        Image(systemName: "trash").font(.system(size: 18)).foregroundStyle(.red)
                    }
                    .accessibilityLabel(String(localized: "清空本页"))
                }

                // 第二行：笔锋 + 压感（仅书写类工具；手形/橡皮不显示）
                if self.config.kind != .eraser && self.config.kind != .hand {
                    HStack(spacing: 12) {
                        Text(String(localized: "笔锋")).font(.caption).foregroundStyle(.secondary)
                        ForEach(PenConfig.Nib.allCases) { nib in
                            Button {
                                self.config.nib = nib
                            } label: {
                                Text(nib.displayName)
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(self.config.nib == nib ? Color.accentColor.opacity(0.18) : Color.gray.opacity(0.1))
                                    .foregroundStyle(self.config.nib == nib ? Color.accentColor : Color.primary)
                                    .cornerRadius(12)
                            }
                        }

                        Divider().frame(height: 22)

                        Text(String(localized: "压感")).font(.caption).foregroundStyle(.secondary)
                        ForEach(PenConfig.Pressure.allCases) { p in
                            Button {
                                self.config.pressure = p
                            } label: {
                                Text(p.displayName)
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(self.config.pressure == p ? Color.accentColor.opacity(0.18) : Color.gray.opacity(0.1))
                                    .foregroundStyle(self.config.pressure == p ? Color.accentColor : Color.primary)
                                    .cornerRadius(12)
                            }
                        }
                    }
                }

                // 第三行：颜色 + 粗细（仅书写类工具；手形/橡皮不显示）
                if self.config.kind != .eraser && self.config.kind != .hand {
                    HStack(spacing: 12) {
                        ForEach(InkPalette.colors) { item in
                            Button {
                                self.config.colorHex = item.hex
                            } label: {
                                Circle()
                                    .fill(Color(uiColor: UIColor(hex: item.hex) ?? .black))
                                    .frame(width: 22, height: 22)
                                    .overlay(
                                        Circle()
                                            .stroke(self.config.colorHex == item.hex ? Color.primary : Color.clear, lineWidth: 2)
                                            .padding(-3)
                                    )
                            }
                            .accessibilityLabel(item.name)
                        }

                        Divider().frame(height: 24)

                        ForEach(InkPalette.widths, id: \.self) { width in
                            Button {
                                self.config.width = width
                            } label: {
                                Circle()
                                    .fill(Color.primary)
                                    .frame(width: min(width + 6, 22), height: min(width + 6, 22))
                                    .overlay(
                                        Circle()
                                            .stroke(self.config.width == width ? Color.accentColor : Color.clear, lineWidth: 2)
                                            .padding(-2)
                                    )
                            }
                            .frame(width: 28)
                            .accessibilityLabel(String(localized: "粗细档位"))
                        }
                    }
                }

                // 第四行：粗细滑块 + 数值（仅书写类工具）。档位用于快速切换，
                // 滑块用于精细调节，范围覆盖更细到更粗，适配不同页面放大比例。
                if self.config.kind != .eraser && self.config.kind != .hand {
                    HStack(spacing: 10) {
                        Text(String(localized: "粗细")).font(.caption).foregroundStyle(.secondary)
                        Slider(value: self.$config.width,
                               in: InkPalette.minWidth...InkPalette.maxWidth, step: 0.5)
                            .frame(width: 200)
                        Text(String(format: "%.1f", self.config.width))
                            .font(.caption.monospacedDigit())
                            .frame(width: 36, alignment: .trailing)
                        Text(String(localized: "点")).font(.caption2).foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
        .background(.regularMaterial)
    }
}
