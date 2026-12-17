import UIKit
import PencilKit

/// 把整本笔记本导出为单个 PDF：每页在「编辑时的画布坐标系」里合成
/// （白底 + 等比底图/纸型 + 1:1 笔迹），再等比居中放入 A4 页面。
/// 这样无论编辑时用的是 iPhone 还是 iPad 画布，笔迹与底图都能精确对齐。
enum NotebookExporter {

    /// A4 纵向，72dpi 下的 point 尺寸。
    static let paperSize = CGSize(width: 595.2, height: 841.9)
    /// 缺省逻辑画布（旧数据没有记录画布尺寸时兜底）。
    private static let fallbackCanvas = CGSize(width: 768, height: 1024)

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
                       documentStore: DocumentStore) throws -> URL {
        guard !notebook.pages.isEmpty else { throw ExportError.empty }

        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: notebook.title,
            kCGPDFContextCreator as String: "羽笔记 QuillNote"
        ]
        let pageRect = CGRect(origin: .zero, size: paperSize)
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect, format: format)

        let fileName = safeFileName(notebook.title) + ".pdf"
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
            for page in notebook.pages {
                context.beginPage()

                // 1) 逻辑画布尺寸：优先用编辑时记录的，缺省用 A4 比例画布。
                let canvasSize = inkStore.canvasSize(for: page.id) ?? fallbackCanvas
                let canvasRect = CGRect(origin: .zero, size: canvasSize)

                // 2) 在逻辑画布坐标系里合成整页（2x 清晰度）。
                let composite = compositeImage(
                    for: page, notebook: notebook,
                    inkStore: inkStore, documentStore: documentStore,
                    canvasRect: canvasRect
                )

                // 3) 等比居中放入 A4 页面。
                let fit = aspectFit(canvasSize, in: pageRect)
                UIColor.white.setFill()
                UIRectFill(pageRect)
                composite.draw(in: fit)
            }
        }
        return url
    }

    /// 合成单页：白底 + 底图/纸型 + 笔迹（笔迹坐标与画布坐标 1:1）。
    private static func compositeImage(for page: Page, notebook: Notebook,
                                       inkStore: InkStore, documentStore: DocumentStore,
                                       canvasRect: CGRect) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = 2
        let renderer = UIGraphicsImageRenderer(size: canvasRect.size, format: format)
        return renderer.image { ctx in
            let cg = ctx.cgContext

            // 白底
            UIColor.white.setFill()
            UIRectFill(canvasRect)

            // 底图
            switch page.kind {
            case .blank:
                drawPaper(notebook.pageTemplate, in: canvasRect, context: cg)
            case .document, .image:
                if let bg = documentStore.backgroundImage(for: page) {
                    bg.draw(in: aspectFit(bg.size, in: canvasRect))
                }
            }

            // 笔迹：以整块逻辑画布为 reference，1:1 叠加，确保与底图对齐。
            let drawing = inkStore.load(pageID: page.id)
            if !drawing.strokes.isEmpty {
                let inkImage = drawing.image(from: canvasRect, scale: 2)
                inkImage.draw(in: canvasRect)
            }
        }
    }

    /// 等比适应并居中。
    private static func aspectFit(_ size: CGSize, in rect: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return rect }
        let scale = min(rect.width / size.width, rect.height / size.height)
        let w = size.width * scale
        let h = size.height * scale
        return CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
    }

    /// 用 CoreGraphics 复刻 PaperBackground 的纸型线条。
    private static func drawPaper(_ template: String, in rect: CGRect, context cg: CGContext) {
        let lineColor = UIColor.blue.withAlphaComponent(0.22).cgColor
        let gridColor = UIColor.gray.withAlphaComponent(0.28).cgColor
        let w = rect.width, h = rect.height

        switch template {
        case "lined":
            cg.setStrokeColor(lineColor); cg.setLineWidth(1)
            var y: CGFloat = 44
            while y < h {
                cg.move(to: CGPoint(x: 0, y: y)); cg.addLine(to: CGPoint(x: w, y: y)); y += 44
            }
            cg.strokePath()
            cg.setStrokeColor(UIColor.red.withAlphaComponent(0.22).cgColor)
            cg.move(to: CGPoint(x: 48, y: 0)); cg.addLine(to: CGPoint(x: 48, y: h)); cg.strokePath()

        case "grid":
            cg.setStrokeColor(gridColor); cg.setLineWidth(0.8)
            var x: CGFloat = 0
            while x <= w { cg.move(to: CGPoint(x: x, y: 0)); cg.addLine(to: CGPoint(x: x, y: h)); x += 40 }
            var y: CGFloat = 0
            while y <= h { cg.move(to: CGPoint(x: 0, y: y)); cg.addLine(to: CGPoint(x: w, y: y)); y += 40 }
            cg.strokePath()

        case "dots":
            cg.setFillColor(gridColor)
            var y: CGFloat = 8
            while y < h {
                var x: CGFloat = 8
                while x < w {
                    cg.fillEllipse(in: CGRect(x: x, y: y, width: 2, height: 2))
                    x += 36
                }
                y += 36
            }

        case "music":
            cg.setStrokeColor(lineColor); cg.setLineWidth(1)
            for i in 0..<5 {
                let y = CGFloat(i) * 12 + 24
                cg.move(to: CGPoint(x: 0, y: y)); cg.addLine(to: CGPoint(x: w, y: y))
            }
            cg.strokePath()

        case "agenda":
            cg.setStrokeColor(lineColor); cg.setLineWidth(1)
            var y: CGFloat = 24
            while y < h {
                cg.move(to: CGPoint(x: 0, y: y)); cg.addLine(to: CGPoint(x: w, y: y)); y += 28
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
