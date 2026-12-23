import Foundation
import CoreGraphics

/// 纸张样式（仅影响背景绘制，不影响任何笔迹坐标）。
enum PaperKind: String, Codable, CaseIterable, Identifiable {
    case plain
    case ruled
    case grid

    var id: String { rawValue }

    var title: String {
        switch self {
        case .plain: return "空白"
        case .ruled: return "横线"
        case .grid:  return "方格"
        }
    }

    var symbol: String {
        switch self {
        case .plain: return "doc"
        case .ruled: return "line.3.horizontal"
        case .grid:  return "grid"
        }
    }
}

/// 页面（只记录元数据；笔迹单独以页面点坐标存 .pencil 文件）。
struct RendererPage: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var paper: PaperKind = .ruled
}

/// 笔记本（文档）。
struct RendererDocument: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var title: String
    var pages: [RendererPage]
    var createdAt: Date
    var modifiedAt: Date
    var isDemo: Bool = false
}

/// 页面点坐标系的固定几何。
///
/// 逻辑画布长边恒为 1400 页面点，比例取 A4（595:842）。所有设备读写的是同一套页面点：
/// 笔迹坐标、线宽都在这个坐标系里，渲染层只负责把整个页面等比映射到屏幕。
enum RendererGeometry {
    static let logicalLongSide: CGFloat = 1400
    static let a4Aspect: CGFloat = 595.0 / 842.0
    static let logicalSize = CGSize(width: logicalLongSide * a4Aspect, height: logicalLongSide)
}
