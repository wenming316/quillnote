import UIKit
import PencilKit

/// 把整本笔记本导出为单个 PDF：每页在「编辑时的画布坐标系」里合成
/// （白底 + 等比底图/纸型 + 1:1 笔迹），再等比居中放入 A4 页面。
/// 这样无论编辑时用的是 iPhone 还是 iPad 画布，笔迹与底图都能精确对齐。
enum NotebookExporter {

    /// A4 纵向，72dpi 下的 point 尺寸。
    static let paperSize = CGSize(width: 595.2, height: 841.9)
    /// 页面逻辑画布尺寸（页面点坐标，长边 1400），与编辑器/缩略图/固化完全同源。
    /// 不读取 .canvas 记录：旧备份里的设备坐标尺寸不能用于页面点坐标笔迹。
    static func logicalCanvasSize(for page: Page, notebook: Notebook,
                                  documentStore: DocumentStore) -> CGSize {
        let aspect: CGFloat
        if page.kind == .blank {
            let paper = PaperSize(rawValue: notebook.paperSize) ?? .a4
            aspect = paper.pointSize.width / max(paper.pointSize.height, 1)
        } else {
            aspect = documentStore.lightweightAspectRatio(for: page) ?? (595.0 / 842.0)
        }
        return InkStore.logicalCanvasSize(backgroundAspect: aspect)
    }

    /// 导出失败原因。
    enum ExportError: LocalizedError {
        case empty
        case failed
        var errorDescription: String? {
            switch self {
            case .empty: return String(localized: "笔记本没有可导出的页面")
            case .failed: return String(localized: "导出失败")
            }
        }
    }

    /// 导出整本到临时目录下的 PDF，返回文件 URL。
    static func export(notebook: Notebook, inkStore: InkStore,
                       documentStore: DocumentStore, textStore: TextStore? = nil,
                       imageStore: ImageAnnotationStore? = nil) throws -> URL {
        guard !notebook.pages.isEmpty else { throw ExportError.empty }
        return try exportPages(notebook.pages, title: notebook.title, notebook: notebook,
                               inkStore: inkStore, documentStore: documentStore,
                               textStore: textStore, imageStore: imageStore)
    }

    /// 导出所选页面（按传入顺序）到单个 PDF，返回文件 URL。
    /// 供缩略栏多选后「导出所选页」使用；纸张/纸型沿用笔记本配置。
    static func exportSelected(_ pages: [Page], of notebook: Notebook,
                               inkStore: InkStore, documentStore: DocumentStore,
                               textStore: TextStore? = nil,
                               imageStore: ImageAnnotationStore? = nil) throws -> URL {
        guard !pages.isEmpty else { throw ExportError.empty }
        return try exportPages(pages, title: notebook.title, notebook: notebook,
                               inkStore: inkStore, documentStore: documentStore,
                               textStore: textStore, imageStore: imageStore)
    }

    /// 核心：把给定页面列表合成为单个 PDF。fileNameTitle 决定输出文件名前缀。
    private static func exportPages(_ pages: [Page], title fileNameTitle: String,
                                    notebook: Notebook, inkStore: InkStore,
                                    documentStore: DocumentStore, textStore: TextStore?,
                                    imageStore: ImageAnnotationStore?) throws -> URL {
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: fileNameTitle,
            kCGPDFContextCreator as String: "羽笔记 QuillNote"
        ]
        // 按笔记本所选纸张尺寸输出 PDF（A3/A4/A5/B5/Letter/Legal）。
        let sheet = PaperSize(rawValue: notebook.paperSize) ?? .a4
        let pageRect = CGRect(origin: .zero, size: sheet.pointSize)
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect, format: format)

        let fileName = safeFileName(fileNameTitle) + ".pdf"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuillNote-Export")
            .appendingPathComponent(fileName)

        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path,
                                           isDirectory: &isDir) {
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
        }
        try? FileManager.default.removeItem(at: url)

        try renderer.writePDF(to: url) { context in
            let cg = context.cgContext
            for page in pages {
                context.beginPage()

                // 1) 逻辑画布尺寸：优先用编辑时记录的，缺省用 A4 比例画布。
                let canvasSize = logicalCanvasSize(for: page, notebook: notebook, documentStore: documentStore)
                let canvasRect = CGRect(origin: .zero, size: canvasSize)

                // 2) 在逻辑画布坐标系里合成整页（2x 清晰度）。
                let composite = compositeImage(
                    for: page, notebook: notebook,
                    inkStore: inkStore, documentStore: documentStore,
                    textStore: textStore, imageStore: imageStore, canvasRect: canvasRect
                )

                // 3) 关键修复：先合成一张与 PDF 页面等尺寸的「不透明白底整页图」，
                //    把内容等比居中贴入；再把这张整页图铺满绘制到 PDF 页面。
                //    这样上下/左右的 aspectFit 留白本身就是白色像素，而不是依赖
                //    PDF context 的 fill（在部分预览器/坐标系下不生效，残留黑边）。
                //    三层保险：整页图白底 + PDF context 填白 + 整页图铺满。
                let fullPage = fullPageImage(composite: composite, in: pageRect)
                cg.saveGState()
                cg.setFillColor(UIColor.white.cgColor)
                cg.fill(pageRect)
                cg.restoreGState()
                fullPage.draw(in: pageRect)
            }
        }
        return url
    }

    /// 固化（图层合并）用：把单页的「白底 + 底图/纸型 + 浮动图片 + 文字 + 笔迹」
    /// 合成为一张位图，作为新的页面底图。与导出/缩略图走完全相同的合成路径，
    /// 确保所见即所得。返回的位图长边为逻辑画布尺寸 × 2（高清）。
    static func flattenedImage(for page: Page, notebook: Notebook, inkStore: InkStore,
                               documentStore: DocumentStore, textStore: TextStore?,
                               imageStore: ImageAnnotationStore?) -> UIImage {
        let canvasSize = logicalCanvasSize(for: page, notebook: notebook, documentStore: documentStore)
        return compositeImage(for: page, notebook: notebook, inkStore: inkStore,
                              documentStore: documentStore, textStore: textStore,
                              imageStore: imageStore,
                              canvasRect: CGRect(origin: .zero, size: canvasSize))
    }

    /// 生成页面缩略图（供左侧缩略栏用）：复用与导出完全相同的合成逻辑，
    /// 再整体等比缩小，确保缩略图与最终 PDF 视觉一致。
    static func thumbnail(for page: Page, notebook: Notebook, inkStore: InkStore,
                          documentStore: DocumentStore, textStore: TextStore?,
                          imageStore: ImageAnnotationStore? = nil,
                          maxSide: CGFloat = 180) -> UIImage {
        let canvasSize = logicalCanvasSize(for: page, notebook: notebook, documentStore: documentStore)
        let canvasRect = CGRect(origin: .zero, size: canvasSize)
        let full = compositeImage(for: page, notebook: notebook, inkStore: inkStore,
                                  documentStore: documentStore, textStore: textStore,
                                  imageStore: imageStore, canvasRect: canvasRect)
        let s = full.size
        guard s.width > 0, s.height > 0 else { return UIImage() }
        let scale = min(maxSide / s.width, maxSide / s.height)
        let target = CGSize(width: max(1, s.width * scale), height: max(1, s.height * scale))
        let fmt = UIGraphicsImageRendererFormat()
        fmt.opaque = true
        let renderer = UIGraphicsImageRenderer(size: target, format: fmt)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setFillColor(UIColor.white.cgColor)
            cg.fill(CGRect(origin: .zero, size: target))
            full.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    /// 合成单页：白底 + 底图/纸型 + 浮动图片 + 文字 + 笔迹（笔迹坐标与画布坐标 1:1）。
    private static func compositeImage(for page: Page, notebook: Notebook,
                                       inkStore: InkStore, documentStore: DocumentStore,
                                       textStore: TextStore?, imageStore: ImageAnnotationStore?,
                                       canvasRect: CGRect) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = 2
        let renderer = UIGraphicsImageRenderer(size: canvasRect.size, format: format)
        return renderer.image { ctx in
            let cg = ctx.cgContext

            // 白底（CoreGraphics 显式填白，避免透明区域在预览时变黑）
            cg.saveGState()
            cg.setFillColor(UIColor.white.cgColor)
            cg.fill(canvasRect)
            cg.restoreGState()

            // 底图
            switch page.kind {
            case .blank:
                drawPaper(notebook.pageTemplate, in: canvasRect, context: cg,
                          gridSpacing: CGFloat(notebook.gridSpacing),
                          lineSpacing: CGFloat(notebook.lineSpacing))
            case .document, .image:
                if let bg = documentStore.backgroundImage(for: page) {
                    bg.draw(in: aspectFit(bg.size, in: canvasRect))
                }
            }

            // 浮动图片对象：按归一化中心与宽度绘制，支持旋转（在文字/笔迹下层）。
            if let imageStore {
                for item in imageStore.items(for: page.id) {
                    guard let img = imageStore.image(for: item) else { continue }
                    let dw = max(24, canvasRect.width * CGFloat(item.width))
                    let dh = max(24, dw * CGFloat(max(0.05, item.aspect)))
                    let cx = canvasRect.width * CGFloat(item.x)
                    let cy = canvasRect.height * CGFloat(item.y)
                    cg.saveGState()
                    cg.translateBy(x: cx, y: cy)
                    cg.rotate(by: CGFloat(item.rotation) * CGFloat.pi / 180)
                    img.draw(in: CGRect(x: -dw / 2, y: -dh / 2, width: dw, height: dh))
                    cg.restoreGState()
                }
            }

            // 文字对象：按归一化坐标绘制（在笔迹下层）。
            if let textStore {
                for item in textStore.items(for: page.id) where !item.text.isEmpty {
                    let size = CGFloat(max(8, min(96, item.fontSize)))
                    let font: UIFont = item.fontName == "system"
                        ? UIFont.systemFont(ofSize: size)
                        : (UIFont(name: item.fontName, size: size) ?? UIFont.systemFont(ofSize: size))
                    let color = UIColor(hex: item.colorHex) ?? .black
                    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
                    let textW = max(60, canvasRect.width * CGFloat(item.width))
                    let origin = CGPoint(x: canvasRect.width * CGFloat(item.x) - textW / 2,
                                         y: canvasRect.height * CGFloat(item.y) - size)
                    let box = CGRect(x: origin.x, y: origin.y, width: textW,
                                     height: canvasRect.height - max(0, origin.y))
                    (item.text as NSString).draw(in: box, withAttributes: attrs)
                }
            }

            // 笔迹：以整块逻辑画布为 reference，1:1 叠加，确保与底图对齐。
            // v3.36：走显示读取口兜最小可见线宽，避免被旧版压细的笔迹在缩略图/导出/固化中消失。
            let drawing = inkStore.loadForDisplay(pageID: page.id)
            if !drawing.strokes.isEmpty {
                let inkImage = drawing.image(from: canvasRect, scale: 2)
                inkImage.draw(in: canvasRect)
            }
        }
    }

    /// 把合成内容等比居中贴入一张与 PDF 页面等尺寸的不透明白底整页图。
    /// 由于整页（含留白）都是白色位图，导出 PDF 时整页铺满即可，绝不会露出黑边。
    private static func fullPageImage(composite: UIImage, in pageRect: CGRect) -> UIImage {
        let fmt = UIGraphicsImageRendererFormat()
        fmt.opaque = true        // 无 alpha 通道：未绘制区域直接是白底而非透明黑
        fmt.scale = 2
        let renderer = UIGraphicsImageRenderer(size: pageRect.size, format: fmt)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            // 显式填白整页（opaque 上下文中同样明确一次，双保险）。
            cg.setFillColor(UIColor.white.cgColor)
            cg.fill(CGRect(origin: .zero, size: pageRect.size))
            let fit = aspectFit(composite.size, in:
                CGRect(origin: .zero, size: pageRect.size))
            composite.draw(in: fit)
        }
    }

    /// 等比适应并居中（保留，供底图等比绘制等场景使用）。
    private static func aspectFit(_ size: CGSize, in rect: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return rect }
        let scale = min(rect.width / size.width, rect.height / size.height)
        let w = size.width * scale
        let h = size.height * scale
        return CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
    }

    /// 用 CoreGraphics 复刻 PaperBackground 的纸型线条（间距参数化）。
    private static func drawPaper(_ template: String, in rect: CGRect, context cg: CGContext,
                                  gridSpacing: CGFloat, lineSpacing: CGFloat) {
        let lineColor = UIColor.blue.withAlphaComponent(0.22).cgColor
        let gridColor = UIColor.gray.withAlphaComponent(0.28).cgColor
        let w = rect.width, h = rect.height
        let grid = max(16, gridSpacing)
        let line = max(20, lineSpacing)

        switch template {
        case "lined":
            cg.setStrokeColor(lineColor); cg.setLineWidth(1)
            var y: CGFloat = line
            while y < h {
                cg.move(to: CGPoint(x: 0, y: y)); cg.addLine(to: CGPoint(x: w, y: y)); y += line
            }
            cg.strokePath()
            cg.setStrokeColor(UIColor.red.withAlphaComponent(0.22).cgColor)
            cg.move(to: CGPoint(x: 48, y: 0)); cg.addLine(to: CGPoint(x: 48, y: h)); cg.strokePath()

        case "grid":
            cg.setStrokeColor(gridColor); cg.setLineWidth(0.8)
            var x: CGFloat = 0
            while x <= w { cg.move(to: CGPoint(x: x, y: 0)); cg.addLine(to: CGPoint(x: x, y: h)); x += grid }
            var y: CGFloat = 0
            while y <= h { cg.move(to: CGPoint(x: 0, y: y)); cg.addLine(to: CGPoint(x: w, y: y)); y += grid }
            cg.strokePath()

        case "dots":
            cg.setFillColor(gridColor)
            var y: CGFloat = grid * 0.2
            while y < h {
                var x: CGFloat = grid * 0.2
                while x < w {
                    cg.fillEllipse(in: CGRect(x: x, y: y, width: 2, height: 2))
                    x += grid
                }
                y += grid
            }

        case "music":
            let gap = max(6, line / 4)
            cg.setStrokeColor(lineColor); cg.setLineWidth(1)
            var top: CGFloat = gap * 2
            while top + gap * 4 < h {
                for i in 0..<5 {
                    let y = top + gap * CGFloat(i)
                    cg.move(to: CGPoint(x: 0, y: y)); cg.addLine(to: CGPoint(x: w, y: y))
                }
                top += gap * 10
            }
            cg.strokePath()

        case "agenda":
            let row = max(36, lineSpacing)
            cg.setStrokeColor(lineColor); cg.setLineWidth(1)
            var y: CGFloat = row * 0.4
            while y < h {
                cg.move(to: CGPoint(x: 0, y: y)); cg.addLine(to: CGPoint(x: w, y: y)); y += row
            }
            cg.strokePath()
            cg.setStrokeColor(UIColor.red.withAlphaComponent(0.22).cgColor)
            cg.move(to: CGPoint(x: 72, y: 0)); cg.addLine(to: CGPoint(x: 72, y: h)); cg.strokePath()

        default:
            break
        }
    }

    /// 非法文件名字符替换为连字符，控制长度。
    private static func safeFileName(_ title: String) -> String {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>"))
            .joined(separator: "-")
        let name = cleaned.isEmpty ? String(localized: "未命名笔记本") : cleaned
        return String(name.prefix(120))
    }
}
