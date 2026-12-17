import Foundation
import CoreGraphics

/// 常用纸张尺寸（导出 PDF 页面大小 + 版式基准）。
enum PaperSize: String, CaseIterable, Identifiable {
    case a3, a4, a5, b5, letter, legal

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .a3: return String(localized: "A3")
        case .a4: return String(localized: "A4")
        case .a5: return String(localized: "A5")
        case .b5: return String(localized: "B5")
        case .letter: return String(localized: "Letter")
        case .legal: return String(localized: "Legal")
        }
    }

    /// PDF 页面尺寸（72dpi 下的 point）。
    var pointSize: CGSize {
        switch self {
        case .a3:    return CGSize(width: 841.89, height: 1190.55)
        case .a4:    return CGSize(width: 595.28, height: 841.89)
        case .a5:    return CGSize(width: 419.53, height: 595.28)
        case .b5:    return CGSize(width: 498.90, height: 708.66)
        case .letter: return CGSize(width: 612, height: 792)
        case .legal:  return CGSize(width: 612, height: 1008)
        }
    }
}

/// 一本笔记本。磁盘上是一个目录：根目录/<id>/，内含 notebook.json + 各页资源。
struct Notebook: Codable, Identifiable, Equatable {
    var id: UUID
    var title: String
    var createdAt: Date
    var modifiedAt: Date
    /// 封面模板标识（如 "classic"、"leather"）。
    var coverTemplate: String
    /// 封面配色标识（CoverPalette.rawValue，如 "navy"、"forest"）。旧数据缺省 navy。
    var coverPalette: String
    /// 正文纸型模板（如 "blank"、"lined"、"grid"、"dots"）。
    var pageTemplate: String
    /// 纸张尺寸（PaperSize.rawValue，默认 a4）。旧数据缺省 a4。
    var paperSize: String
    /// 网格/点阵间距（point），默认 40；仅对 grid/dots 生效。
    var gridSpacing: Int
    /// 横格/日程行距（point），默认 44；仅对 lined/agenda/music 生效。
    var lineSpacing: Int
    /// 软删除时间；nil 表示在书架，非 nil 表示在回收站。
    var deletedAt: Date?
    /// 所属文件夹名；nil/空 表示未归档（在“全部笔记”）。
    var folder: String?
    /// 页面元信息（顺序即显示顺序）。
    var pages: [Page]

    init(id: UUID = UUID(), title: String = "", coverTemplate: String = "classic",
         coverPalette: String = "navy", pageTemplate: String = "lined",
         paperSize: String = "a4", gridSpacing: Int = 40, lineSpacing: Int = 44,
         folder: String? = nil) {
        self.id = id
        self.title = title.isEmpty ? String(localized: "未命名笔记本") : title
        self.createdAt = Date()
        self.modifiedAt = self.createdAt
        self.coverTemplate = coverTemplate
        self.coverPalette = coverPalette
        self.pageTemplate = pageTemplate
        self.paperSize = paperSize
        self.gridSpacing = gridSpacing
        self.lineSpacing = lineSpacing
        self.deletedAt = nil
        self.folder = folder
        self.pages = []
    }

    /// 兼容旧数据：旧 notebook.json 没有 folder 字段时按 nil 解码，避免整个资料库读取失败。
    enum CodingKeys: String, CodingKey {
        case id, title, createdAt, modifiedAt, coverTemplate, coverPalette, pageTemplate,
             paperSize, gridSpacing, lineSpacing, deletedAt, folder, pages
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        modifiedAt = try c.decode(Date.self, forKey: .modifiedAt)
        coverTemplate = try c.decodeIfPresent(String.self, forKey: .coverTemplate) ?? "classic"
        coverPalette = try c.decodeIfPresent(String.self, forKey: .coverPalette) ?? "navy"
        pageTemplate = try c.decodeIfPresent(String.self, forKey: .pageTemplate) ?? "lined"
        paperSize = try c.decodeIfPresent(String.self, forKey: .paperSize) ?? "a4"
        gridSpacing = try c.decodeIfPresent(Int.self, forKey: .gridSpacing) ?? 40
        lineSpacing = try c.decodeIfPresent(Int.self, forKey: .lineSpacing) ?? 44
        deletedAt = try c.decodeIfPresent(Date.self, forKey: .deletedAt)
        folder = try c.decodeIfPresent(String.self, forKey: .folder)
        pages = try c.decodeIfPresent([Page].self, forKey: .pages) ?? []
    }

    var isTrashed: Bool { deletedAt != nil }
}

/// 一页。kind 决定内容来源：空白手写页 / 导入文档页。
struct Page: Codable, Identifiable, Equatable {
    var id: UUID
    var kind: Kind
    /// 手写笔迹文件名（相对笔记本目录），PencilKit 的 .pencil 数据。
    var inkFile: String?
    /// 导入文档页：原始文件（PDF）在笔记本目录内的文件名 + 页码。
    var sourceFile: String?
    var sourcePage: Int?
    /// 是否为书签/收藏页（快速定位用）。旧数据缺省 false。
    var isBookmarked: Bool

    enum Kind: String, Codable, Equatable {
        case blank      // 空白/模板纸，纯手写
        case document   // PDF/docx/txt 导入页，底下是渲染内容，上面可手写
        case image      // 插入的图片页
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, inkFile, sourceFile, sourcePage, isBookmarked
    }

    init(id: UUID = UUID(), kind: Kind = .blank) {
        self.id = id
        self.kind = kind
        self.inkFile = nil
        self.sourceFile = nil
        self.sourcePage = nil
        self.isBookmarked = false
    }

    /// 兼容旧数据：旧 notebook.json 没有 isBookmarked 字段时按 false 解码。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        kind = try c.decode(Kind.self, forKey: .kind)
        inkFile = try c.decodeIfPresent(String.self, forKey: .inkFile)
        sourceFile = try c.decodeIfPresent(String.self, forKey: .sourceFile)
        sourcePage = try c.decodeIfPresent(Int.self, forKey: .sourcePage)
        isBookmarked = try c.decodeIfPresent(Bool.self, forKey: .isBookmarked) ?? false
    }
}

/// 纸型模板定义。
enum PageTemplate: String, CaseIterable, Identifiable {
    case blank, lined, grid, dots, music, agenda

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .blank: return String(localized: "空白")
        case .lined: return String(localized: "横线")
        case .grid: return String(localized: "方格")
        case .dots: return String(localized: "点阵")
        case .music: return String(localized: "五线谱")
        case .agenda: return String(localized: "日程")
        }
    }
}

/// 封面模板定义。
enum CoverTemplate: String, CaseIterable, Identifiable {
    case classic, leather, linen, minimal

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .classic: return String(localized: "经典")
        case .leather: return String(localized: "皮革")
        case .linen: return String(localized: "布纹")
        case .minimal: return String(localized: "简约")
        }
    }
}
