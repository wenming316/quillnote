import Foundation
import SwiftUI

/// 封面配色方案（自定义模板可选）。
enum CoverPalette: String, CaseIterable, Identifiable {
    case navy, forest, crimson, amber, slate, plum

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .navy: return String(localized: "藏青")
        case .forest: return String(localized: "墨绿")
        case .crimson: return String(localized: "朱红")
        case .amber: return String(localized: "琥珀")
        case .slate: return String(localized: "石墨")
        case .plum: return String(localized: "梅紫")
        }
    }

    /// 封面主色。
    var base: Color {
        switch self {
        case .navy: return Color(red: 0.17, green: 0.24, blue: 0.31)
        case .forest: return Color(red: 0.18, green: 0.37, blue: 0.31)
        case .crimson: return Color(red: 0.48, green: 0.18, blue: 0.23)
        case .amber: return Color(red: 0.54, green: 0.35, blue: 0.17)
        case .slate: return Color(red: 0.29, green: 0.32, blue: 0.35)
        case .plum: return Color(red: 0.35, green: 0.23, blue: 0.42)
        }
    }

    /// 封面深色（渐变末端）。
    var deep: Color {
        switch self {
        case .navy: return Color(red: 0.10, green: 0.15, blue: 0.20)
        case .forest: return Color(red: 0.10, green: 0.23, blue: 0.19)
        case .crimson: return Color(red: 0.31, green: 0.10, blue: 0.14)
        case .amber: return Color(red: 0.35, green: 0.22, blue: 0.10)
        case .slate: return Color(red: 0.18, green: 0.20, blue: 0.22)
        case .plum: return Color(red: 0.22, green: 0.14, blue: 0.29)
        }
    }

    /// 封面浅色（纹理与文字点缀）。
    var light: Color {
        switch self {
        case .navy: return Color(red: 0.66, green: 0.78, blue: 0.87)
        case .forest: return Color(red: 0.66, green: 0.82, blue: 0.74)
        case .crimson: return Color(red: 0.88, green: 0.66, blue: 0.69)
        case .amber: return Color(red: 0.91, green: 0.78, blue: 0.60)
        case .slate: return Color(red: 0.75, green: 0.78, blue: 0.80)
        case .plum: return Color(red: 0.79, green: 0.68, blue: 0.85)
        }
    }
}

/// 一套笔记本模板：封面样式 + 封面配色 + 正文纸型。
/// 内置模板与用户自定义模板都用同一结构，便于统一选择与持久化。
struct NotebookTemplate: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var cover: String    // CoverTemplate.rawValue
    var palette: String  // CoverPalette.rawValue
    var page: String     // PageTemplate.rawValue
    var paperSize: String
    var gridSpacing: Int
    var lineSpacing: Int
    var builtin: Bool

    var coverStyle: CoverTemplate { CoverTemplate(rawValue: cover) ?? .classic }
    var coverPalette: CoverPalette { CoverPalette(rawValue: palette) ?? .navy }
    var pageStyle: PageTemplate { PageTemplate(rawValue: page) ?? .lined }
    var paper: PaperSize { PaperSize(rawValue: paperSize) ?? .a4 }

    /// 兼容旧模板（无版式字段）解码。
    enum CodingKeys: String, CodingKey {
        case id, name, cover, palette, page, paperSize, gridSpacing, lineSpacing, builtin
    }

    init(id: String, name: String, cover: String, palette: String, page: String,
         paperSize: String = "a4", gridSpacing: Int = 40, lineSpacing: Int = 44,
         builtin: Bool) {
        self.id = id
        self.name = name
        self.cover = cover
        self.palette = palette
        self.page = page
        self.paperSize = paperSize
        self.gridSpacing = gridSpacing
        self.lineSpacing = lineSpacing
        self.builtin = builtin
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        cover = try c.decode(String.self, forKey: .cover)
        palette = try c.decode(String.self, forKey: .palette)
        page = try c.decode(String.self, forKey: .page)
        paperSize = try c.decodeIfPresent(String.self, forKey: .paperSize) ?? "a4"
        gridSpacing = try c.decodeIfPresent(Int.self, forKey: .gridSpacing) ?? 40
        lineSpacing = try c.decodeIfPresent(Int.self, forKey: .lineSpacing) ?? 44
        builtin = try c.decodeIfPresent(Bool.self, forKey: .builtin) ?? false
    }

    /// 六套常用格式模板，覆盖四种封面与六种正文纸型。
    static let builtins: [NotebookTemplate] = [
        NotebookTemplate(id: "builtin-1", name: String(localized: "经典学习"),
                         cover: "classic", palette: "navy", page: "lined",
                         lineSpacing: 44, builtin: true),
        NotebookTemplate(id: "builtin-2", name: String(localized: "商务简约"),
                         cover: "minimal", palette: "slate", page: "blank", builtin: true),
        NotebookTemplate(id: "builtin-3", name: String(localized: "手账方格"),
                         cover: "leather", palette: "amber", page: "grid",
                         gridSpacing: 40, builtin: true),
        NotebookTemplate(id: "builtin-4", name: String(localized: "子弹笔记"),
                         cover: "linen", palette: "forest", page: "dots",
                         gridSpacing: 36, builtin: true),
        NotebookTemplate(id: "builtin-5", name: String(localized: "乐谱本"),
                         cover: "classic", palette: "plum", page: "music",
                         lineSpacing: 48, builtin: true),
        NotebookTemplate(id: "builtin-6", name: String(localized: "日程规划"),
                         cover: "minimal", palette: "crimson", page: "agenda",
                         lineSpacing: 60, builtin: true)
    ]
}
