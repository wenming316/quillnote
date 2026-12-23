import Foundation
import SwiftUI
import CoreText
import UIKit

/// 画布上的一段文字对象。坐标用归一化 0~1（相对画布宽高），跨设备/尺寸稳定。
struct TextAnnotation: Codable, Identifiable, Equatable {
    var id: UUID
    var pageID: UUID
    var text: String
    var x: Double          // 中心点 x（0~1）
    var y: Double          // 中心点 y（0~1）
    var fontSize: Double
    var fontName: String   // UIFont/PostScript 名称；"system" 表示系统字体
    var colorHex: String
    var width: Double      // 文本框宽度占画布比例（0~1），控制换行

    init(id: UUID = UUID(), pageID: UUID, text: String = "",
         x: Double = 0.5, y: Double = 0.5, fontSize: Double = 20,
         fontName: String = "system", colorHex: String = "#1C1C1E",
         width: Double = 0.8) {
        self.id = id
        self.pageID = pageID
        self.text = text
        self.x = x
        self.y = y
        self.fontSize = fontSize
        self.fontName = fontName
        self.colorHex = colorHex
        self.width = width
    }
}

/// 文字对象持久化：每本笔记本一个 texts.json，与笔迹分离。
final class TextStore: ObservableObject {
    @Published private(set) var items: [TextAnnotation] = []

    private let fileManager = FileManager.default
    private var directory: URL

    init(directory: URL) {
        self.directory = directory
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        load()
    }

    /// @StateObject 初建时尚无笔记本目录，出现后重绑到真实目录并重新载入。
    func rebind(directory: URL) {
        guard self.directory != directory else { return }
        self.directory = directory
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        load()
    }

    private var url: URL { directory.appendingPathComponent("texts.json") }

    private func load() {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([TextAnnotation].self, from: data) else {
            items = []
            return
        }
        items = decoded
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func items(for pageID: UUID) -> [TextAnnotation] {
        items.filter { $0.pageID == pageID }
    }

    @discardableResult
    func add(_ item: TextAnnotation) -> TextAnnotation {
        items.append(item)
        persist()
        return item
    }

    func update(_ item: TextAnnotation) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[idx] = item
        persist()
    }

    func remove(id: UUID) {
        items.removeAll { $0.id == id }
        persist()
    }

    /// 删除某页全部文字（删页时用）。
    func remove(pageID: UUID) {
        items.removeAll { $0.pageID == pageID }
        persist()
    }
}

// MARK: - 字体

/// 一个可选字体。
struct FontOption: Identifiable, Hashable {
    let name: String        // UIFont name / PostScript name，"system" 表示系统
    let displayName: String
    var id: String { name }

    func uiFont(size: CGFloat) -> UIFont {
        if name == "system" { return UIFont.systemFont(ofSize: size) }
        return UIFont(name: name, size: size) ?? UIFont.systemFont(ofSize: size)
    }
}

/// 已导入的自定义字体文件。
struct ImportedFont: Codable, Identifiable, Equatable {
    var id: String          // 文件名（含扩展名）
    var displayName: String
    var postScriptName: String
}

/// 自定义字体仓库：导入 ttf/otf 到沙盒，用 CoreText 注册到进程，下次启动自动重注册。
final class FontStore: ObservableObject {
    @Published private(set) var imported: [ImportedFont] = []

    private let fileManager = FileManager.default
    private let root: URL

    init() {
        let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = docs.appendingPathComponent("QuillNote/Fonts", isDirectory: true)
        try? fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        load()
        reregisterAll()
    }

    private var indexURL: URL { root.appendingPathComponent("index.json") }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([ImportedFont].self, from: data) else {
            imported = []
            return
        }
        imported = decoded
    }

    private func persistIndex() {
        if let data = try? JSONEncoder().encode(imported) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    /// App 启动时把已保存字体重新注册到当前进程（session 作用域仅进程内有效）。
    private func reregisterAll() {
        for font in imported {
            let url = root.appendingPathComponent(font.id)
            guard fileManager.fileExists(atPath: url.path) else { continue }
            _ = registerFont(at: url)
        }
    }

    /// 注册字体到当前进程，返回是否成功。iOS 仅支持 .process / .persistent。
    @discardableResult
    private func registerFont(at url: URL) -> Bool {
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }

    /// 读取字体 descriptor 属性（iOS 上用 C 函数，Swift overlay 无 object(forKey:)）。
    private func descriptorString(_ descriptor: CTFontDescriptor, _ key: CFString) -> String? {
        guard let value = CTFontDescriptorCopyAttribute(descriptor, key) else { return nil }
        return value as? String
    }

    /// 系统预置字体（精选常用中英文字体，动态取可用名称）。
    var systemOptions: [FontOption] {
        var result = [FontOption(name: "system", displayName: String(localized: "系统默认"))]
        let preferredFamilies = [
            "PingFang SC", "Heiti SC", "Songti SC", "Kaiti SC", "STSong", "STHeiti",
            "Arial", "Georgia", "Times New Roman", "Courier New"
        ]
        var seen = Set<String>()
        for family in preferredFamilies {
            let names = UIFont.fontNames(forFamilyName: family)
            for name in names where !seen.contains(name) {
                seen.insert(name)
                result.append(FontOption(name: name, displayName: name))
            }
        }
        return result
    }

    var importedOptions: [FontOption] {
        imported.map { FontOption(name: $0.postScriptName, displayName: $0.displayName) }
    }

    var allOptions: [FontOption] { systemOptions + importedOptions }

    /// 从 descriptor 里安全读取字体族名（正确 key 是 kCTFontFamilyNameAttribute / kCTFontNameAttribute）。
    /// - kCTFontNameAttribute          -> PostScript 名称
    /// - kCTFontFamilyNameAttribute    -> 族名
    /// - kCTFontDisplayNameAttribute   -> 显示名
    private func fontMeta(_ descriptor: CTFontDescriptor) -> (ps: String?, family: String?, display: String?) {
        let ps = descriptorString(descriptor, kCTFontNameAttribute)
        let family = descriptorString(descriptor, kCTFontFamilyNameAttribute)
        let display = descriptorString(descriptor, kCTFontDisplayNameAttribute)
        return (ps, family, display)
    }

    /// 从文件 URL 导入字体。
    /// 流程：校验扩展名 -> 复制到沙盒 -> 先注册 -> 从已注册字体读取真实
    /// PostScript 名（用于 UIFont(name:) 匹配）-> 更新索引。
    /// descriptor 的属性 key 必须用 kCTFontNameAttribute（此前误用
    /// kCTFontPostScriptNameKey 导致读取恒为 nil、导入失败）。
    @discardableResult
    func importFont(from url: URL) -> ImportedFont? {
        let ext = url.pathExtension.lowercased()
        guard ext == "ttf" || ext == "otf" else { return nil }

        let originalName = url.deletingPathExtension().lastPathComponent
        // 用原始文件名做存储名，避免依赖尚未读到的 psName。
        var fileName = "\(originalName).\(ext)"
        // 清理文件名中的非法字符。
        let invalid = CharacterSet(charactersIn: "/\\:%")
        fileName = fileName.components(separatedBy: invalid).joined()
        if fileName.isEmpty { fileName = "font-\(UUID().uuidString).\(ext)" }

        let dest = root.appendingPathComponent(fileName)
        if fileManager.fileExists(atPath: dest.path) {
            _ = CTFontManagerUnregisterFontsForURL(dest as CFURL, .process, nil)
            try? fileManager.removeItem(at: dest)
        }
        guard let data = try? Data(contentsOf: url),
              (try? data.write(to: dest, options: .atomic)) != nil else { return nil }

        // 先注册到进程；注册成功后 CoreText 才能解析出字体的真实属性。
        _ = registerFont(at: dest)

        // 从注册后的字体 descriptors 读取 psName / 族名 / 显示名。
        let descriptors = (CTFontManagerCreateFontDescriptorsFromURL(dest as CFURL) as? [CTFontDescriptor]) ?? []
        var psName: String?
        var family: String?
        var display: String?
        for d in descriptors {
            let meta = fontMeta(d)
            if psName == nil { psName = meta.ps }
            if family == nil { family = meta.family }
            if display == nil { display = meta.display }
        }

        // 兜底1：descriptor 读不到 psName 时，从已注册字体里按族名反查 UIFont 的真实名称。
        if psName == nil, let fam = family ?? display {
            psName = UIFont.fontNames(forFamilyName: fam).first
        }
        // 兜底2：仍读不到，接受注册后系统可见的原始名。
        if psName == nil {
            psName = UIFont.fontNames(forFamilyName: originalName).first ?? originalName
        }

        let resolvedPS = psName ?? originalName
        let ok = registerFont(at: dest)
        guard ok || UIFont(name: resolvedPS, size: 12) != nil else {
            try? fileManager.removeItem(at: dest)
            return nil
        }

        let finalDisplay = display ?? family ?? resolvedPS
        imported.removeAll { $0.id == fileName || $0.postScriptName == resolvedPS }
        let item = ImportedFont(id: fileName, displayName: finalDisplay, postScriptName: resolvedPS)
        imported.append(item)
        persistIndex()
        return item
    }

    func removeFont(_ font: ImportedFont) {
        let url = root.appendingPathComponent(font.id)
        _ = CTFontManagerUnregisterFontsForURL(url as CFURL, .process, nil)
        try? fileManager.removeItem(at: url)
        imported.removeAll { $0.id == font.id }
        persistIndex()
    }
}
