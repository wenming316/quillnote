import Foundation
import UIKit
import PDFKit

/// 文档素材管理：导入 PDF/docx/txt 生成可批注文档页，插入图片页，渲染页面背景。
/// 素材统一放在笔记本目录的 assets/ 子目录；批注仍按 page.id 独立存 .pencil（见 InkStore），
/// 因此文档页/图片页的批注与空白页走完全相同的稳定逻辑。
final class DocumentStore {
    enum DocError: LocalizedError {
        case unsupported(String)
        case badPDF
        case badImage

        var errorDescription: String? {
            switch self {
            case .unsupported(let ext): return String(format: String(localized: "暂不支持格式 %@"), ext)
            case .badPDF: return String(localized: "PDF 文件无法读取")
            case .badImage: return String(localized: "图片无法读取")
            }
        }
    }

    private let fileManager = FileManager.default
    /// 笔记本目录。
    let directory: URL
    private var assetsDir: URL { directory.appendingPathComponent("assets", isDirectory: true) }

    init(directory: URL) {
        self.directory = directory
        try? fileManager.createDirectory(at: assetsDir, withIntermediateDirectories: true)
    }

    /// 页面素材的绝对 URL。
    func assetURL(for page: Page) -> URL? {
        guard let rel = page.sourceFile else { return nil }
        return directory.appendingPathComponent(rel)
    }

    // MARK: - 文档导入

    /// 导入文档，返回要插入笔记本的页列表（PDF 每页一页）。
    func importDocument(url: URL) throws -> [Page] {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        let ext = url.pathExtension.lowercased()
        let pdfURL: URL
        switch ext {
        case "pdf":
            pdfURL = try copyToAssets(url, ext: "pdf")
        case "txt":
            let converted = try TextToPDF.convert(txtAt: url)
            pdfURL = try moveToAssets(converted, ext: "pdf")
        case "doc", "docx":
            let xml = try DocxZipReader.read("word/document.xml", in: url)
            let text = DocxTextParser.parse(xml: xml)
            let content = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? String(localized: "无法提取文档文字，请在 Word/Pages 中另存为 PDF 后导入以保留完整版式")
                : text
            let converted = try TextToPDF.convert(
                text: content,
                title: url.deletingPathExtension().lastPathComponent
            )
            pdfURL = try moveToAssets(converted, ext: "pdf")
        default:
            throw DocError.unsupported(ext)
        }
        return try pages(forPDF: pdfURL)
    }

    /// 依据 PDF 页数生成文档页，sourceFile 为相对笔记本目录的路径。
    private func pages(forPDF pdfURL: URL) throws -> [Page] {
        guard let doc = PDFDocument(url: pdfURL), doc.pageCount > 0 else { throw DocError.badPDF }
        let rel = "assets/" + pdfURL.lastPathComponent
        var result: [Page] = []
        for i in 0..<doc.pageCount {
            var page = Page(kind: .document)
            page.sourceFile = rel
            page.sourcePage = i
            result.append(page)
        }
        return result
    }

    // MARK: - 图片导入

    /// 从文件 URL 插入图片页。
    func importImage(url: URL) throws -> Page {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), UIImage(data: data) != nil else {
            throw DocError.badPDF
        }
        let ext = url.pathExtension.lowercased()
        let stored = try writeToAssets(data, ext: ext.isEmpty ? "jpg" : ext)
        return imagePage(relPath: "assets/" + stored.lastPathComponent)
    }

    /// 从相册数据插入图片页（PhotosPicker），统一转 JPEG 入库。
    func importImage(data: Data) throws -> Page {
        guard let image = UIImage(data: data),
              let jpeg = image.jpegData(compressionQuality: 0.92) else {
            throw DocError.badImage
        }
        let stored = try writeToAssets(jpeg, ext: "jpg")
        return imagePage(relPath: "assets/" + stored.lastPathComponent)
    }

    private func imagePage(relPath: String) -> Page {
        var page = Page(kind: .image)
        page.sourceFile = relPath
        return page
    }

    // MARK: - 背景渲染（供显示与导出共用）

    /// 渲染某页的背景图；空白页返回 nil（由 PaperBackground 负责）。
    func backgroundImage(for page: Page, targetWidth: CGFloat = 1400) -> UIImage? {
        switch page.kind {
        case .document:
            guard let rel = page.sourceFile, let idx = page.sourcePage,
                  let doc = PDFDocument(url: directory.appendingPathComponent(rel)),
                  let pdfPage = doc.page(at: idx) else { return nil }
            let box = pdfPage.bounds(for: .mediaBox)
            let scale = targetWidth / max(box.width, 1)
            let size = CGSize(width: targetWidth, height: max(1, box.height * scale))
            return pdfPage.thumbnail(of: size, for: .mediaBox)
        case .image:
            guard let rel = page.sourceFile else { return nil }
            return UIImage(contentsOfFile: directory.appendingPathComponent(rel).path)
        case .blank:
            return nil
        }
    }

    /// 该页文档/图片的实际宽高比（用于导出时保持比例）。
    func aspectRatio(for page: Page) -> CGFloat {
        guard let img = backgroundImage(for: page, targetWidth: 600) else { return 595.0 / 842.0 }
        return img.size.width / max(img.size.height, 1)
    }

    // MARK: - 文件操作

    private func uniqueAssetURL(ext: String) -> URL {
        assetsDir.appendingPathComponent("\(UUID().uuidString).\(ext)")
    }

    private func copyToAssets(_ url: URL, ext: String) throws -> URL {
        let dest = uniqueAssetURL(ext: ext)
        try fileManager.copyItem(at: url, to: dest)
        return dest
    }

    private func moveToAssets(_ url: URL, ext: String) throws -> URL {
        let dest = uniqueAssetURL(ext: ext)
        if fileManager.fileExists(atPath: dest.path) { try fileManager.removeItem(at: dest) }
        try fileManager.moveItem(at: url, to: dest)
        return dest
    }

    private func writeToAssets(_ data: Data, ext: String) throws -> URL {
        let dest = uniqueAssetURL(ext: ext)
        try data.write(to: dest, options: .atomic)
        return dest
    }
}
