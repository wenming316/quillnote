import Foundation
import UIKit
import PDFKit
import WebKit
import ImageIO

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

    /// 底图位图安全上限：长边像素与总像素。
    /// 超长表格页（真实宽高比可低至 0.1 甚至更小）若按 1400pt 宽直接换算，
    /// 高度会到几万像素，PDFKit 的 thumbnail 会被内部上限截断/改变比例，
    /// 结果只画出局部一条。这里统一换算到安全像素预算内，保证比例与实际页面完全一致。
    static let maxBackgroundSide: CGFloat = 4096
    static let maxBackgroundPixels: CGFloat = 12_000_000

    /// 在保持宽高比的前提下，把期望宽度收敛到安全像素预算内。
    static func cappedBackgroundSize(aspect: CGFloat, desiredWidth: CGFloat) -> CGSize {
        let a: CGFloat = (aspect.isFinite && aspect > 0) ? aspect : (595.0 / 842.0)
        let w0 = max(desiredWidth, 32)
        let h0 = w0 / a
        let sideScale = Self.maxBackgroundSide / max(w0, h0)
        let pixelScale = sqrt(Self.maxBackgroundPixels / max(w0 * h0, 1))
        let s = min(1, sideScale, pixelScale)
        return CGSize(width: max(1, floor(w0 * s)), height: max(1, floor(h0 * s)))
    }

    /// 渲染某页的背景图；空白页返回 nil（由 PageBackgroundView 负责纸型）。
    func backgroundImage(for page: Page, targetWidth: CGFloat = 1400) -> UIImage? {
        switch page.kind {
        case .document:
            guard let rel = page.sourceFile, let idx = page.sourcePage else { return nil }
            let url = directory.appendingPathComponent(rel)
            guard let doc = PDFDocument(url: url), let pdfPage = doc.page(at: idx),
                  let aspect = Self.pdfAspect(pdfPage) else { return nil }
            let size = Self.cappedBackgroundSize(aspect: aspect, desiredWidth: targetWidth)
            // 用 CoreGraphics 按确定比例自绘：不走 PDFKit.thumbnail（大页面会被内部尺寸上限截断）。
            return Self.renderPDFPage(url: url, index: idx, size: size)
        case .image:
            guard let rel = page.sourceFile else { return nil }
            let url = directory.appendingPathComponent(rel)
            return Self.downsampledImage(url: url, maxPixel: Int(Self.maxBackgroundSide))
        case .blank:
            return nil
        }
    }

    /// 该页文档/图片的实际宽高比（用于导出时保持比例）。
    func aspectRatio(for page: Page) -> CGFloat {
        if let a = lightweightAspectRatio(for: page) { return a }
        return 595.0 / 842.0
    }

    /// 轻量宽高比：不渲染整页图片，直接从 PDF 页面盒（含旋转）/ 图片头信息读取。
    func lightweightAspectRatio(for page: Page) -> CGFloat? {
        switch page.kind {
        case .document:
            guard let rel = page.sourceFile, let idx = page.sourcePage,
                  let doc = PDFDocument(url: directory.appendingPathComponent(rel)),
                  let pdfPage = doc.page(at: idx) else { return nil }
            return Self.pdfAspect(pdfPage)
        case .image:
            guard let rel = page.sourceFile else { return nil }
            let url = directory.appendingPathComponent(rel)
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else {
                // 兜底：退化为读图片尺寸（会解码，仅异常路径）
                guard let img = UIImage(contentsOfFile: url.path),
                      img.size.width > 0, img.size.height > 0 else { return nil }
                return img.size.width / img.size.height
            }
            let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
            let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
            guard w > 0, h > 0 else { return nil }
            let orient = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            // EXIF 方向 5...8 为 90°/270° 旋转，显示时宽高互换（与 UIImage 解码结果一致）
            let swap = orient >= 5 && orient <= 8
            let a = swap ? CGFloat(h / w) : CGFloat(w / h)
            return (a.isFinite && a > 0) ? a : nil
        case .blank:
            return nil
        }
    }

    // MARK: - 底图绘制细节

    /// PDF 页在显示方向的宽高比（考虑页面自身 /Rotate）。
    private static func pdfAspect(_ page: PDFPage) -> CGFloat? {
        let box = page.bounds(for: .mediaBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let rot = ((page.rotation % 360) + 360) % 360
        let swapped = (rot == 90 || rot == 270)
        let a = swapped ? box.height / box.width : box.width / box.height
        return (a.isFinite && a > 0) ? a : nil
    }

    /// 用 CoreGraphics 把 PDF 指定页按「显示方向」等比绘制到指定像素尺寸的位图上。
    private static func renderPDFPage(url: URL, index: Int, size: CGSize) -> UIImage? {
        guard let cgDoc = CGPDFDocument(url as CFURL),
              let cgPage = cgDoc.page(at: index + 1) else { return nil }
        let rect = CGRect(origin: .zero, size: size)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: fmt)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setFillColor(UIColor.white.cgColor)
            cg.fill(rect)
            cg.saveGState()
            // UIKit 上下文 y 轴向下：先翻成 PDF 的 y 轴向上坐标系，
            // 再用 getDrawingTransform 处理页面旋转并等比铺满 rect。
            cg.translateBy(x: 0, y: size.height)
            cg.scaleBy(x: 1, y: -1)
            let t = cgPage.getDrawingTransform(.mediaBox, rect: rect, rotate: 0,
                                               preserveAspectRatio: true)
            cg.concatenate(t)
            cg.drawPDFPage(cgPage)
            cg.restoreGState()
        }
    }

    /// 图片页底图：超大图按长边降采样（保留方向），避免整图解码占用巨量内存。
    private static func downsampledImage(url: URL, maxPixel: Int) -> UIImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return UIImage(contentsOfFile: url.path)
        }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let pw = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        let ph = (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        let longest = max(pw, ph)
        if longest <= Double(maxPixel * 2), let img = UIImage(contentsOfFile: url.path) {
            return img
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true
        ]
        if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
            return UIImage(cgImage: cg)
        }
        return UIImage(contentsOfFile: url.path)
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

    /// 把「底图+笔迹」合成后的位图作为新底图素材写入 assets，
    /// 返回相对笔记本目录的路径（assets/xxx.png）。用于"固化"后替换页面素材。
    func saveFlattenedImage(_ image: UIImage) throws -> String {
        guard let data = image.pngData() else { throw DocError.badImage }
        let stored = try writeToAssets(data, ext: "png")
        return "assets/" + stored.lastPathComponent
    }

    // MARK: - EPUB 导入

    /// 导入 epub：经 WebKit 高保真渲染并分页合成 PDF，再走标准 PDF 页管线。
    @MainActor
    func importEpub(url: URL) async throws -> [Page] {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        let pdfURL = try await EpubImporter.convert(epubURL: url)
        let stored = try moveToAssets(pdfURL, ext: "pdf")
        return try pages(forPDF: stored)
    }
}

// MARK: - EPUB 解析与渲染（纯原生，零第三方依赖，iOS 16.6 兼容）

enum EpubError: LocalizedError {
    case badEpub
    case noOPF
    case noSpine
    case renderFailed

    var errorDescription: String? {
        switch self {
        case .badEpub: return String(localized: "epub 文件无法读取")
        case .noOPF: return String(localized: "epub 缺少内容清单，无法解析章节")
        case .noSpine: return String(localized: "epub 没有可阅读的章节")
        case .renderFailed: return String(localized: "epub 页面渲染失败")
        }
    }
}

/// 轻量 XML 解析：从 container.xml 取 OPF 路径；从 OPF 取 manifest(id→href) 与 spine(阅读顺序)。
final class EpubXMLParser: NSObject, XMLParserDelegate {
    private var manifest: [String: String] = [:]
    private var spine: [String] = []
    private var targetAttr: String?
    private var targetElement: String?
    private var firstValue: String?

    static func firstAttribute(_ attr: String, in data: Data, element: String) -> String? {
        let p = EpubXMLParser()
        p.targetAttr = attr
        p.targetElement = element
        let parser = XMLParser(data: data)
        parser.delegate = p
        parser.parse()
        return p.firstValue
    }

    static func parseOPF(_ data: Data) -> (manifest: [String: String], spine: [String]) {
        let p = EpubXMLParser()
        let parser = XMLParser(data: data)
        parser.delegate = p
        parser.parse()
        return (p.manifest, p.spine)
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let local = (elementName.components(separatedBy: ":").last) ?? elementName
        if let te = targetElement, local == te, let ta = targetAttr,
           let v = attributeDict[ta], firstValue == nil {
            firstValue = v
        }
        if local == "item", let id = attributeDict["id"], let href = attributeDict["href"] {
            manifest[id] = href
        } else if local == "itemref", let idref = attributeDict["idref"] {
            if attributeDict["linear"] != "no" { spine.append(idref) }
        }
    }
}

/// EPUB → 分页 PDF 转换器。
/// 解包 zip → 解析 container.xml/opf → 按 spine 顺序用 WebKit 渲染每章 →
/// 系统 UIPrintPageRenderer 按 A4 分页合成 PDF。文字/图片/基础样式高保真，
/// 复杂版式与内嵌字体可能与专用阅读器略有差异（与业界同类方案一致）。
@MainActor
final class EpubImporter {
    private let pageWidth: CGFloat = 595   // A4 宽（pt）
    private let pageHeight: CGFloat = 842  // A4 高（pt）

    static func convert(epubURL: URL) async throws -> URL {
        try await EpubImporter().run(epubURL: epubURL)
    }

    private func run(epubURL: URL) async throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("epub-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        try DocxZipReader.unzipAll(in: epubURL, to: root)

        // 1) 定位 OPF：优先 container.xml 的 full-path，失败则全包搜索任意 .opf。
        var opfURL: URL?
        if let cdata = try? Data(contentsOf: root.appendingPathComponent("META-INF/container.xml")),
           let rel = EpubXMLParser.firstAttribute("full-path", in: cdata, element: "rootfile"),
           !rel.isEmpty {
            let cleaned = rel.removingPercentEncoding ?? rel
            let candidate = root.appendingPathComponent(cleaned)
            if fm.fileExists(atPath: candidate.path) { opfURL = candidate }
        }
        if opfURL == nil {
            opfURL = Self.findFiles(in: root, exts: ["opf"]).first
        }
        guard let resolvedOPF = opfURL, let opfData = try? Data(contentsOf: resolvedOPF) else {
            throw EpubError.noOPF
        }

        // 2) 解析 manifest/spine，按多策略发现章节文件。
        let (manifest, spine) = EpubXMLParser.parseOPF(opfData)
        let opfDir = resolvedOPF.deletingLastPathComponent()
        var chapters: [URL] = []

        // 策略 A：严格按 spine 阅读顺序。
        for idref in spine {
            guard let href = manifest[idref] else { continue }
            if let url = Self.resolveChapter(href, base: opfDir), fm.fileExists(atPath: url.path) {
                chapters.append(url)
            }
        }
        // 策略 B：spine 对不上时，用 manifest 里所有 xhtml/html 兜底（按文件名排序）。
        if chapters.isEmpty {
            for href in manifest.values {
                if let url = Self.resolveChapter(href, base: opfDir), fm.fileExists(atPath: url.path) {
                    chapters.append(url)
                }
            }
            chapters = Self.dedup(chapters).sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
        // 策略 C：连 manifest 都解析不出，全包搜索 xhtml/html/htm（排除 META-INF）。
        if chapters.isEmpty {
            chapters = Self.findFiles(in: root, exts: ["xhtml", "html", "htm"])
                .filter { !$0.path.contains("/META-INF/") }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
        guard !chapters.isEmpty else { throw EpubError.noSpine }

        // 3) 逐章渲染 PDF 并合并。
        let merged = PDFDocument()
        for chapter in chapters {
            guard let data = await renderChapter(chapter, root: root),
                  let doc = PDFDocument(data: data) else { continue }
            for i in 0..<doc.pageCount {
                if let p = doc.page(at: i) { merged.insert(p, at: merged.pageCount) }
            }
        }
        guard merged.pageCount > 0 else { throw EpubError.renderFailed }

        let outURL = fm.temporaryDirectory.appendingPathComponent("epub-\(UUID().uuidString).pdf")
        guard merged.write(to: outURL) else { throw EpubError.renderFailed }
        return outURL
    }

    /// 解析章节 href：去 fragment、URL 解码、处理相对子目录；忽略纯锚点与外部链接。
    private static func resolveChapter(_ href: String, base: URL) -> URL? {
        var h = href
        if let frag = h.range(of: "#") { h = String(h[..<frag.lowerBound]) }
        if h.isEmpty { return nil }
        if h.hasPrefix("http://") || h.hasPrefix("https://") || h.hasPrefix("mailto:") { return nil }
        let cleaned = h.removingPercentEncoding ?? h
        return base.appendingPathComponent(cleaned)
    }

    /// 递归查找指定扩展名的文件。
    private static func findFiles(in dir: URL, exts: [String]) -> [URL] {
        var result: [URL] = []
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: nil) else { return result }
        for case let url as URL in enumerator {
            if exts.contains(url.pathExtension.lowercased()) { result.append(url) }
        }
        return result
    }

    private static func dedup(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls.filter { seen.insert($0.path).inserted }
    }

    /// 渲染单章为 A4 分页 PDF data。
    /// 关键：用 WKWebView 官方 pdf(configuration:)（iOS 15+）而非 UIPrintPageRenderer——
    /// 后者对离屏 webview 常绘出空白页；前者由 WebKit 内部完成合成与分页，稳定出图。
    private func renderChapter(_ url: URL, root: URL) async -> Data? {
        let config = WKWebViewConfiguration()
        // 注入基础样式：图片不溢出、正文可读，尽量保留原书 CSS。
        let css = """
        document.addEventListener("DOMContentLoaded", function () {
          var s = document.createElement('style');
          s.innerHTML = 'html,body{margin:0;padding:10px 16px;}img{max-width:100%;height:auto;}body{font-family:-apple-system,"PingFang SC","Helvetica Neue",sans-serif;-webkit-text-size-adjust:100%;line-height:1.6;font-size:15px;}';
          if (document.head) document.head.appendChild(s);
        });
        """
        config.userContentController.addUserScript(
            WKUserScript(source: css, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        )
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight),
                            configuration: config)
        web.isHidden = false
        web.alpha = 0.01  // 挂在可见 window 上但几乎不可见；pdf() 渲染内容不受 alpha 影响。
        web.isUserInteractionEnabled = false

        // 把离屏 webview 挂到当前可见 window，保证 WebKit 完成渲染合成（否则 pdf 可能空白）。
        let keyWindow = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
        keyWindow?.addSubview(web)
        defer { web.removeFromSuperview() }

        // 每章独立加载器：didFinish / 超时只作用于本页 continuation，互不干扰。
        let loader = EpubPageLoader()
        await loader.load(web, url: url, root: root)

        // didFinish 后再等一个渲染周期，降低偶发空白概率。
        try? await Task.sleep(nanoseconds: 200_000_000)

        // 不设 rect：默认捕获整个可滚动内容，WebKit 按 webview 宽度（A4 宽）自动分页。
        do {
            return try await web.pdf(configuration: WKPDFConfiguration())
        } catch {
            return nil
        }
    }

}

/// 单页 WKWebView 加载协调器：把 didFinish/didFail 转成一次性 continuation，
/// 带超时保险与"只 resume 一次"保护，避免多章节之间互相放行。
private final class EpubPageLoader: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var lock = NSLock()
    private var finished = false

    func load(_ web: WKWebView, url: URL, root: URL) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            lock.lock(); continuation = c; finished = false; lock.unlock()
            web.navigationDelegate = self
            web.loadFileURL(url, allowingReadAccessTo: root)
            // 超时保险：8 秒内未完成也放行，避免坏章节卡死整本导入。
            DispatchQueue.global().asyncAfter(deadline: .now() + 8) { [weak self] in
                self?.complete()
            }
        }
    }

    private func complete() {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // didFinish 可能早于真实绘制，稍等再继续。
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.complete()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        complete()
    }
}
