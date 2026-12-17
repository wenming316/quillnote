import Foundation
import UIKit
import PencilKit

/// 画笔配置：工具种类 + 颜色 + 粗细。Equatable 便于视图判断是否需要重建工具。
struct PenConfig: Equatable {
    enum Kind: String, CaseIterable, Identifiable {
        case pencil   // 铅笔
        case pen      // 钢笔（原生压感笔锋）
        case marker   // 软笔 / 荧光笔
        case eraser   // 橡皮
        case lasso    // 套索（选择/移动笔迹）

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .pencil: return String(localized: "铅笔")
            case .pen:    return String(localized: "钢笔")
            case .marker: return String(localized: "软笔")
            case .eraser: return String(localized: "橡皮")
            case .lasso:  return String(localized: "套索")
            }
        }

        var symbol: String {
            switch self {
            case .pencil: return "pencil"
            case .pen:    return "pen.nib"
            case .marker: return "highlighter"
            case .eraser: return "eraser"
            case .lasso:  return "lasso"
            }
        }
    }

    var kind: Kind = .pen
    /// 十六进制颜色，如 "#1C1C1E"。
    var colorHex: String = "#1C1C1E"
    /// 笔宽（点）。橡皮/套索忽略。
    var width: CGFloat = 3

    var uiColor: UIColor { UIColor(hex: colorHex) ?? .black }

    /// 根据配置构造 PencilKit 工具——全部为 iOS16 稳定 API。
    func makeTool() -> PKTool {
        switch kind {
        case .pencil:
            return PKInkingTool(.pencil, color: uiColor, width: width)
        case .pen:
            return PKInkingTool(.pen, color: uiColor, width: width)
        case .marker:
            // 荧光笔给一个最小可视宽度，半透明效果由 PencilKit 提供。
            return PKInkingTool(.marker, color: uiColor.withAlphaComponent(0.55), width: max(width, 8))
        case .eraser:
            return PKEraserTool(.vector)
        case .lasso:
            return PKLassoTool()
        }
    }
}

/// 调色板颜色项（Identifiable，供 ForEach 使用）。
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

    /// 预设笔宽档位：细 / 中 / 粗。
    static let widths: [CGFloat] = [2, 4, 8, 14]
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
