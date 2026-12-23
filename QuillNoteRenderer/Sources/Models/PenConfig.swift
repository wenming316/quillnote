import Foundation
import UIKit
import PencilKit

/// 画笔配置：工具种类 + 笔锋 + 压感 + 颜色 + 粗细。
/// 全部映射到 iOS16 稳定的 PencilKit API。
struct PenConfig: Equatable {
    // 笔类别
    enum Kind: String, CaseIterable, Identifiable {
        case hand     // 手形：浏览/翻页/移动页面，不绘制（默认）
        case pencil   // 铅笔
        case pen      // 钢笔
        case brush    // 毛笔
        case marker   // 软笔 / 荧光笔
        case eraser   // 橡皮

        var id: String { rawValue }
        var displayName: String {
            switch self {
            case .hand:   return String(localized: "手形")
            case .pencil: return String(localized: "铅笔")
            case .pen:    return String(localized: "钢笔")
            case .brush:  return String(localized: "毛笔")
            case .marker: return String(localized: "软笔")
            case .eraser: return String(localized: "橡皮")
            }
        }
        var symbol: String {
            switch self {
            case .hand:   return "hand.raised"  // 单独的 "hand" 不是有效 SF Symbol，会渲染为空白；hand.raised 自 iOS13 起可用
            case .pencil: return "pencil"
            case .pen:    return "pencil.tip"      // pen.nib 是 iOS17 符号，16.6 上为空白
            case .brush:  return "paintbrush"
            case .marker: return "highlighter"
            case .eraser: return "eraser"
            }
        }
    }

    /// 笔锋：影响笔画边缘形态与宽度。
    enum Nib: String, CaseIterable, Identifiable {
        case fine     // 尖锋
        case medium   // 中锋
        case broad    // 扁锋 / 毛笔感

        var id: String { rawValue }
        var displayName: String {
            switch self {
            case .fine:   return String(localized: "尖锋")
            case .medium: return String(localized: "中锋")
            case .broad:  return String(localized: "扁锋")
            }
        }
        /// 宽度倍率：尖锋细、扁锋宽。
        var widthFactor: CGFloat {
            switch self {
            case .fine:   return 0.6
            case .medium: return 1.0
            case .broad:  return 1.8
            }
        }
    }

    /// 压感：PencilKit 的 pen/pencil 原生响应 Apple Pencil 力度。
    /// - on：用压感笔（笔迹随力度粗细变化）
    /// - off：用接近等宽的 marker 模拟"无压感"效果
    enum Pressure: String, CaseIterable, Identifiable {
        case off, on

        var id: String { rawValue }
        var displayName: String {
            switch self {
            case .off: return String(localized: "关")
            case .on:  return String(localized: "开")
            }
        }
    }

    // 默认手形浏览态：打开笔记不绘制，手指仅用于翻页/移动整页，避免误画。
    var kind: Kind = .hand
    var nib: Nib = .medium
    var pressure: Pressure = .on
    /// 十六进制颜色，如 "#1C1C1E"。
    var colorHex: String = "#1C1C1E"
    /// 基础笔宽（点）。
    var width: CGFloat = 4

    var uiColor: UIColor { UIColor(hex: colorHex) ?? .black }

    /// 根据配置构造 PencilKit 工具。
    /// 手形浏览态的"不绘制"由画布 drawingPolicy = .pencilOnly 控制（见 InkCanvasView），
    /// 这里仍返回常规笔工具：手指不画，Apple Pencil 拿起即可直接书写。
    func makeTool() -> PKTool {
        // 橡皮：bitmap 只擦除笔尖触碰到的部分（vector 会整条擦掉，已弃用）。
        if kind == .eraser {
            return PKEraserTool(.bitmap)
        }
        // 手形：返回默认钢笔；手指不绘制由 drawingPolicy 保证，Pencil 可直接写。
        if kind == .hand {
            return PKInkingTool(.pen, color: uiColor,
                                width: max(InkPalette.minWidth, width * nib.widthFactor))
        }

        // 基础宽度 = 用户档位 × 笔锋倍率（下限放到 minWidth，允许画很细的笔）。
        let baseWidth = max(InkPalette.minWidth, width * nib.widthFactor)

        // 压感关闭：用 marker 模拟等宽（marker 对力度响应弱，接近固定宽度）。
        // 不再把下限钳到 4，否则选细笔时会被强制加粗。
        if pressure == .off {
            return PKInkingTool(.marker, color: uiColor.withAlphaComponent(0.9),
                                width: max(baseWidth, InkPalette.minWidth))
        }

        // 压感开启：按笔类别选原生压感笔
        let inkType: PKInkingTool.InkType
        let color: UIColor
        let toolWidth: CGFloat
        switch kind {
        case .pencil:
            inkType = .pencil
            color = uiColor
            toolWidth = baseWidth
        case .marker:
            inkType = .marker
            color = uiColor.withAlphaComponent(0.55)
            toolWidth = baseWidth
        case .brush:
            // 毛笔：用压感 pen + 半透明墨色 + 更宽笔锋，模拟提按浓淡与铺毫。
            inkType = .pen
            color = uiColor.withAlphaComponent(0.82)
            toolWidth = baseWidth * 1.6
        default: // .pen
            inkType = .pen
            color = uiColor
            toolWidth = baseWidth
        }
        return PKInkingTool(inkType, color: color, width: toolWidth)
    }
}

/// 调色板颜色项。
struct InkColorOption: Identifiable, Equatable {
    let name: String
    let hex: String
    var id: String { hex }
}

/// 常用调色板。
enum InkPalette {
    static let colors: [InkColorOption] = [
        InkColorOption(name: "黑", hex: "#1C1C1E"),
        InkColorOption(name: "蓝", hex: "#007AFF"),
        InkColorOption(name: "红", hex: "#FF3B30"),
        InkColorOption(name: "绿", hex: "#34C759"),
        InkColorOption(name: "橙", hex: "#FF9500"),
        InkColorOption(name: "紫", hex: "#AF52DE"),
        InkColorOption(name: "棕", hex: "#8E5A3C"),
        InkColorOption(name: "灰", hex: "#8E8E93")
    ]

    /// 粗细档位（点）。8 档覆盖从极细到很粗，便于页面放大后选细笔、缩小后选粗笔。
    static let widths: [CGFloat] = [0.5, 1, 2, 4, 8, 12, 20, 32]
    /// 滑块调节的上下限：下限比原档位更细，适配高倍放大；上限更粗。
    static let minWidth: CGFloat = 0.5
    static let maxWidth: CGFloat = 64
}

// MARK: - UIColor 十六进制便捷构造
extension UIColor {
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let value = UInt32(s, radix: 16) else { return nil }
        let r = CGFloat((value >> 16) & 0xFF) / 255
        let g = CGFloat((value >> 8) & 0xFF) / 255
        let b = CGFloat(value & 0xFF) / 255
        self.init(red: r, green: g, blue: b, alpha: 1)
    }
}
