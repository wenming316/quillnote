import Foundation
import UIKit
import PDFKit

/// 把纯文本排版成 PDF，导入后即可像 PDF 一样在上面手写批注。
/// 纯原生实现（UIKit + PDFKit），零第三方依赖，兼容 iOS 16.6。
enum TextToPDF {

    enum Paper {
        case a4, letter
        var size: CGSize {
            switch self {
            case .a4: return CGSize(width: 595, height: 842)       // pt
            case .letter: return CGSize(width: 612, height: 792)
            }
        }
    }

    static func convert(txtAt url: URL, paper: Paper = .a4) throws -> URL {
        let text: String
        if let s = try? String(contentsOf: url, encoding: .utf8) {
            text = s
        } else if let s = try? String(contentsOf: url, encoding: .utf16) {
            text = s
        } else {
            text = try String(contentsOf: url, encoding: .isoLatin1)
        }
        return try convert(text: text, title: url.deletingPathExtension().lastPathComponent, paper: paper)
    }

    static func convert(text: String, title: String, paper: Paper = .a4) throws -> URL {
        let margin: CGFloat = 56
        let fontSize: CGFloat = 14
        let lineHeight: CGFloat = fontSize * 1.5
        let page = paper.size
        let usable = CGSize(width: page.width - margin * 2, height: page.height - margin * 2)
        let maxCharsPerLine = max(1, Int(usable.width / fontSize))   // 中文等宽近似

        // 简单折行（按字符，兼顾中英文）。
        var lines: [String] = []
        for paragraph in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var current = ""
            for ch in paragraph {
                current.append(ch)
                if current.count >= maxCharsPerLine {
                    lines.append(current)
                    current = ""
                }
            }
            lines.append(current)
        }
        let linesPerPage = max(1, Int(usable.height / lineHeight))
        let pageCount = max(1, (lines.count + linesPerPage - 1) / linesPerPage)

        let safeTitle = title.isEmpty ? "文本" : title
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(safeTitle)-text-\(UUID().uuidString).pdf")
        let format = UIGraphicsPDFRendererFormat()
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: page), format: format)

        try renderer.writePDF(to: output) { context in
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 20), .foregroundColor: UIColor.black
            ]
            let bodyAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: fontSize), .foregroundColor: UIColor.darkGray
            ]
            for p in 0..<pageCount {
                context.beginPage()
                if p == 0 {
                    (safeTitle as NSString).draw(at: CGPoint(x: margin, y: margin - 10), withAttributes: titleAttrs)
                }
                let start = p * linesPerPage
                let end = min(start + linesPerPage, lines.count)
                var y = margin + (p == 0 ? 30 : 0)
                for i in start..<end {
                    (lines[i] as NSString).draw(at: CGPoint(x: margin, y: y), withAttributes: bodyAttrs)
                    y += lineHeight
                }
            }
        }
        return output
    }
}
