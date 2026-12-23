import Foundation
import UIKit
import PencilKit
import SwiftUI

/// 画笔配置（新工程精简版）。
/// 笔宽是「页面点」的绝对数值，与设备无关：不随屏幕大小换算，渲染层整体缩放时线宽同比缩放。
struct RendererPen: Equatable {
    enum Kind: String, CaseIterable, Identifiable {
        case hand
        case pen
        case pencil
        case marker
        case brush
        case eraser

        var id: String { rawValue }

        var title: String {
            switch self {
            case .hand:   return "手形"
            case .pen:    return "钢笔"
            case .pencil: return "铅笔"
            case .marker: return "荧光"
            case .brush:  return "毛笔"
            case .eraser: return "橡皮"
            }
        }

        var symbol: String {
            switch self {
            case .hand:   return "hand.raised"
            case .pen:    return "pencil.tip"
            case .pencil: return "pencil"
            case .marker: return "highlighter"
            case .brush:  return "paintbrush"
            case .eraser: return "eraser"
            }
        }
    }

    var kind: Kind = .pen
    var colorHex: String = "#1C1C1E"
    var width: CGFloat = 6

    var uiColor: UIColor { UIColor(hex: colorHex) ?? .black }

    func makeTool() -> PKTool {
        let w = max(0.5, width)
        switch kind {
        case .eraser:
            return PKEraserTool(.bitmap)
        case .hand:
            return PKInkingTool(.pen, color: uiColor, width: w)
        case .pen:
            return PKInkingTool(.pen, color: uiColor, width: w)
        case .pencil:
            return PKInkingTool(.pencil, color: uiColor, width: w)
        case .marker:
            return PKInkingTool(.marker, color: uiColor.withAlphaComponent(0.62), width: w)
        case .brush:
            return PKInkingTool(.pen, color: uiColor.withAlphaComponent(0.82), width: w * 1.6)
        }
    }
}

enum RendererPalette {
    static let colors: [String] = [
        "#1C1C1E", "#007AFF", "#FF3B30", "#34C759", "#FF9500", "#AF52DE", "#8E8A8A"
    ]
}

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

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        var value: UInt64 = 0
        Scanner(string: s).scanHexInt64(&value)
        let r = Double((value >> 16) & 0xFF) / 255
        let g = Double((value >> 8) & 0xFF) / 255
        let b = Double(value & 0xFF) / 255
        self.init(red: r, green: g, blue: b)
    }
}
