import SwiftUI
import UIKit
import PencilKit

/// 页面缩略图：纸张背景 + 页面点笔迹，一次合成，供页面管理面板使用。
enum RendererThumbnail {
    static func make(drawing: PKDrawing, paper: PaperKind, logicalSize: CGSize, width: CGFloat) -> UIImage {
        let scale = width / logicalSize.width
        let size = CGSize(width: width, height: (logicalSize.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = UIScreen.main.scale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            let pageRect = CGRect(origin: .zero, size: logicalSize)
            // 在缩放后的页面点坐标系里绘制纸张（线宽与网格比例与主画布一致）
            cg.saveGState()
            cg.scaleBy(x: scale, y: scale)
            PaperDraw.draw(in: cg, rect: pageRect, style: paper)
            cg.restoreGState()

            guard !drawing.strokes.isEmpty else { return }
            let image = drawing.image(from: pageRect, scale: scale * UIScreen.main.scale)
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}

/// 导出结果（用于 sheet 展示 + 分享）。
struct ExportResult: Identifiable {
    let id = UUID()
    let url: URL
    let pageCount: Int
}

/// 文档导出：整篇按页面点尺寸逐页输出矢量 PDF（纸张背景 + 笔迹）。
/// 笔迹直接从存储原样读取（页面点坐标），不做任何坐标改写。
enum RendererExport {
    static func exportPDF(document: RendererDocument, store: RendererInkStore, logicalSize: CGSize) -> ExportResult? {
        let pageRect = CGRect(origin: .zero, size: logicalSize)
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: document.title,
            kCGPDFContextCreator as String: "QuillNoteRenderer"
        ]
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect, format: format)
        let data = renderer.pdfData { ctx in
            for page in document.pages {
                ctx.beginPage()
                let cg = ctx.cgContext
                PaperDraw.draw(in: cg, rect: pageRect, style: page.paper)
                let drawing = store.load(pageID: page.id)
                guard !drawing.strokes.isEmpty else { continue }
                let image = drawing.image(from: pageRect, scale: 2)
                image.draw(in: pageRect)
            }
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(sanitized(document.title) + ".pdf")
        do {
            try data.write(to: url, options: .atomic)
            return ExportResult(url: url, pageCount: document.pages.count)
        } catch {
            return nil
        }
    }

    private static func sanitized(_ title: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = trimmed.components(separatedBy: invalid).joined(separator: "-")
        return cleaned.isEmpty ? "未命名笔记" : cleaned
    }
}

/// 导出完成面板：文件名、页数、大小 + 系统分享/存储到「文件」。
struct ExportDoneSheet: View {
    let result: ExportResult
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Image(systemName: "doc.richtext.fill")
                    .font(.system(size: 50))
                    .foregroundColor(.accentColor)
                Text(result.url.lastPathComponent)
                    .font(.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                Text("共 \(result.pageCount) 页 · \(fileSizeText)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                ShareLink(item: result.url) {
                    Label("分享 / 存储到「文件」", systemImage: "square.and.arrow.up")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 10))
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 24)
                .padding(.top, 8)
                Spacer()
            }
            .padding(.top, 32)
            .navigationTitle("导出 PDF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private var fileSizeText: String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: result.url.path)
        let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
