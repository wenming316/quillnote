import Foundation
import UIKit
import PencilKit

/// 图案库与手写签名库。
/// - 预设图案：用贝塞尔曲线程序化生成 PKDrawing，可插入任意页。
/// - 手写签名：用户手写后以 .pencil 持久化到 App 文档目录（全局，不属于单本），可命名/重命名/删除/插入。
final class StickerStore: ObservableObject {
    @Published private(set) var signatures: [Signature] = []

    struct Signature: Identifiable, Codable, Equatable {
        let id: UUID
        var name: String
        var createdAt: Date
    }

    private let fm = FileManager.default
    private let root: URL

    init() {
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = docs.appendingPathComponent("QuillNote/.signatures", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        load()
    }

    private var indexURL: URL { root.appendingPathComponent("index.json") }
    private func fileURL(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString + ".pencil") }
    private func thumbURL(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString + ".png") }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let arr = try? JSONDecoder().decode([Signature].self, from: data) else { return }
        signatures = arr.sorted { $0.createdAt > $1.createdAt }
    }

    private func persistIndex() {
        if let data = try? JSONEncoder().encode(signatures) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    @discardableResult
    func createSignature(name: String, drawing: PKDrawing) -> Signature {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let sig = Signature(id: UUID(),
                            name: trimmed.isEmpty ? String(localized: "未命名签名") : trimmed,
                            createdAt: Date())
        signatures.insert(sig, at: 0)
        persistIndex()
        // 先生成缩略图缓存——此刻 drawing 是内存中的原生笔迹，控制点最稳；
        // 且必须在 saveDrawing 发出 objectWillChange 之前完成，避免列表重绘时缓存未就绪。
        // 列表只读 PNG，彻底不碰 PencilKit 的 image 渲染。
        cacheThumbnail(drawing, for: sig)
        saveDrawing(drawing, for: sig)
        return sig
    }

    func saveDrawing(_ drawing: PKDrawing, for sig: Signature) {
        let data = drawing.dataRepresentation()
        try? data.write(to: fileURL(sig.id), options: .atomic)
        objectWillChange.send()
    }

    func drawing(for sig: Signature) -> PKDrawing {
        guard let data = try? Data(contentsOf: fileURL(sig.id)),
              let d = try? PKDrawing(data: data) else { return PKDrawing() }
        return d
    }

    /// 用纯 CoreGraphics 把笔迹控制点连成线，生成缩略图 PNG 缓存。
    /// 完全绕开 `PKDrawing.image(from:scale:)`（该 API 在本环境对某些 stroke 会崩溃）。
    private func cacheThumbnail(_ drawing: PKDrawing, for sig: Signature) {
        guard let png = Self.renderThumbnailPNG(drawing) else { return }
        try? png.write(to: thumbURL(sig.id), options: .atomic)
    }

    /// 读取签名缩略图；旧版本签名没有缓存时，按需用磁盘笔迹补生成一次。
    /// 返回 UIImage 供列表显示——纯 UIKit/ImageIO，不触发 PencilKit 渲染。
    func thumbnailImage(for sig: Signature) -> UIImage? {
        if let data = try? Data(contentsOf: thumbURL(sig.id)),
           let img = UIImage(data: data) { return img }
        // 兼容旧数据：从磁盘笔迹补生成缓存。
        let d = drawing(for: sig)
        cacheThumbnail(d, for: sig)
        if let data = try? Data(contentsOf: thumbURL(sig.id)) {
            return UIImage(data: data)
        }
        return nil
    }

    func rename(_ sig: Signature, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let i = signatures.firstIndex(where: { $0.id == sig.id }) {
            signatures[i].name = trimmed
            persistIndex()
        }
    }

    func delete(_ sig: Signature) {
        signatures.removeAll { $0.id == sig.id }
        persistIndex()
        try? fm.removeItem(at: fileURL(sig.id))
        try? fm.removeItem(at: thumbURL(sig.id))
    }

    // MARK: - 图片签名

    /// 把导入的签名图片（png/jpg/heic…）描摹成 PencilKit 笔迹，从而完全复用
    /// 手写签名的存储、插入、套索缩放/旋转与 PDF 导出流程，无需新增数据结构。
    /// 原理：白底合成后灰度二值化，逐行扫描每段连续墨迹，转成一条水平 stroke。
    /// 全程只用 iOS 16 稳定 API（controlPoints + 7 参 PKStrokePoint），
    /// 不依赖 PKDrawing.image / PKStrokeMask，避开历史渲染崩溃点。
    static func signatureDrawing(from image: UIImage, targetHeight: CGFloat = 160) -> PKDrawing? {
        let srcW = image.size.width, srcH = image.size.height
        guard srcW > 1, srcH > 1 else { return nil }
        let scale = min(targetHeight / srcH, 2.0)
        let outSize = CGSize(width: srcW * scale, height: srcH * scale)
        guard outSize.width > 1, outSize.height > 1 else { return nil }

        // 统一合成到白底：透明 png 的透明区会变白，浅色背景签名也能正确取墨迹。
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.opaque = true
        fmt.scale = 1
        let flat = UIGraphicsImageRenderer(size: outSize, format: fmt).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: outSize))
            image.draw(in: CGRect(origin: .zero, size: outSize))
        }
        guard let cg = flat.cgImage,
              let provider = cg.dataProvider,
              let cfdata = provider.data,
              let bytes = CFDataGetBytePtr(cfdata) else { return nil }
        let bpr = cg.bytesPerRow, bpp = cg.bitsPerPixel / 8
        let w = cg.width, h = cg.height
        guard bpp >= 3, w > 1, h > 1 else { return nil }

        let ink = PKInk(.pen, color: .black)
        var strokes: [PKStroke] = []
        let stepY = 2          // 每 2 行采样，线宽略大于行距以连成连续墨迹
        let stepX = 2          // 水平采样步长，控制总控制点数量
        let threshold = 180    // 亮度阈值：低于此值视为笔画
        let lineWidth: CGFloat = 3.2

        var y = 0
        while y < h {
            var runStart: Int? = nil
            var x = 0
            // x == w 作为哨兵列，强制收尾行末最后一段墨迹。
            while x <= w {
                let dark: Bool
                if x == w {
                    dark = false
                } else {
                    let off = y * bpr + x * bpp
                    let lum = (Int(bytes[off]) + Int(bytes[off + 1]) + Int(bytes[off + 2])) / 3
                    dark = lum < threshold
                }
                if dark {
                    if runStart == nil { runStart = x }
                } else if let s = runStart {
                    var pts: [CGPoint] = []
                    var px = s
                    while px < x {
                        pts.append(CGPoint(x: px, y: y))
                        px += stepX
                    }
                    if x - 1 >= s, px != x - 1 { pts.append(CGPoint(x: x - 1, y: y)) }
                    if pts.count >= 2 {
                        let sp = pts.enumerated().map { i, p in
                            PKStrokePoint(location: p,
                                          timeOffset: Double(i) * 0.001,
                                          size: CGSize(width: lineWidth, height: lineWidth),
                                          opacity: 1, force: 1, azimuth: 0, altitude: 0)
                        }
                        let path = PKStrokePath(controlPoints: sp, creationDate: Date())
                        strokes.append(PKStroke(ink: ink, path: path,
                                                transform: .identity, mask: nil))
                    }
                    runStart = nil
                }
                x += 1
            }
            y += stepY
        }
        guard !strokes.isEmpty else { return nil }
        return PKDrawing(strokes: strokes)
    }

    // MARK: - 预设图案

    enum PresetShape: String, CaseIterable, Identifiable {
        case check, cross, star, heart, arrow, circle, square, triangle

        var id: String { rawValue }
        var name: String {
            switch self {
            case .check:    return String(localized: "对勾")
            case .cross:    return String(localized: "叉号")
            case .star:     return String(localized: "星形")
            case .heart:    return String(localized: "爱心")
            case .arrow:    return String(localized: "箭头")
            case .circle:   return String(localized: "圆形")
            case .square:   return String(localized: "方形")
            case .triangle: return String(localized: "三角")
            }
        }

        func paths(in rect: CGRect) -> [UIBezierPath] {
            let f: (CGPoint) -> CGPoint = { p in
                CGPoint(x: rect.minX + p.x * rect.width,
                        y: rect.minY + p.y * rect.height)
            }
            switch self {
            case .check:
                let p = UIBezierPath()
                p.move(to: f(CGPoint(x: 0.12, y: 0.52)))
                p.addLine(to: f(CGPoint(x: 0.38, y: 0.80)))
                p.addLine(to: f(CGPoint(x: 0.90, y: 0.18)))
                return [p]
            case .cross:
                let a = UIBezierPath()
                a.move(to: f(CGPoint(x: 0.15, y: 0.15)))
                a.addLine(to: f(CGPoint(x: 0.85, y: 0.85)))
                let b = UIBezierPath()
                b.move(to: f(CGPoint(x: 0.85, y: 0.15)))
                b.addLine(to: f(CGPoint(x: 0.15, y: 0.85)))
                return [a, b]
            case .star:
                let p = UIBezierPath()
                let n = 5
                for i in 0..<(n * 2) {
                    let angle = -Double.pi / 2 + Double(i) * Double.pi / Double(n)
                    let r: CGFloat = (i % 2 == 0) ? 0.48 : 0.20
                    let q = f(CGPoint(x: 0.5 + CGFloat(cos(angle)) * r,
                                      y: 0.5 + CGFloat(sin(angle)) * r))
                    if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
                }
                p.close()
                return [p]
            case .heart:
                let p = UIBezierPath()
                p.move(to: f(CGPoint(x: 0.50, y: 0.88)))
                p.addCurve(to: f(CGPoint(x: 0.08, y: 0.38)),
                           controlPoint1: f(CGPoint(x: 0.04, y: 0.62)),
                           controlPoint2: f(CGPoint(x: 0.05, y: 0.24)))
                p.addCurve(to: f(CGPoint(x: 0.50, y: 0.22)),
                           controlPoint1: f(CGPoint(x: 0.20, y: 0.12)),
                           controlPoint2: f(CGPoint(x: 0.42, y: 0.18)))
                p.addCurve(to: f(CGPoint(x: 0.92, y: 0.38)),
                           controlPoint1: f(CGPoint(x: 0.58, y: 0.18)),
                           controlPoint2: f(CGPoint(x: 0.95, y: 0.24)))
                p.addCurve(to: f(CGPoint(x: 0.50, y: 0.88)),
                           controlPoint1: f(CGPoint(x: 0.95, y: 0.62)),
                           controlPoint2: f(CGPoint(x: 0.95, y: 0.62)))
                return [p]
            case .arrow:
                let p = UIBezierPath()
                p.move(to: f(CGPoint(x: 0.10, y: 0.50)))
                p.addLine(to: f(CGPoint(x: 0.90, y: 0.50)))
                p.move(to: f(CGPoint(x: 0.60, y: 0.22)))
                p.addLine(to: f(CGPoint(x: 0.90, y: 0.50)))
                p.addLine(to: f(CGPoint(x: 0.60, y: 0.78)))
                return [p]
            case .circle:
                return [UIBezierPath(ovalIn: rect.insetBy(dx: rect.width * 0.08,
                                                          dy: rect.height * 0.08))]
            case .square:
                return [UIBezierPath(rect: rect.insetBy(dx: rect.width * 0.10,
                                                        dy: rect.height * 0.10))]
            case .triangle:
                let p = UIBezierPath()
                p.move(to: f(CGPoint(x: 0.50, y: 0.12)))
                p.addLine(to: f(CGPoint(x: 0.90, y: 0.86)))
                p.addLine(to: f(CGPoint(x: 0.10, y: 0.86)))
                p.close()
                return [p]
            }
        }
    }

    /// 生成预设图案笔迹（仅用 iOS 16 稳定 API：controlPoints + 7 参 PKStrokePoint）。
    static func presetDrawing(_ shape: PresetShape, side: CGFloat = 220) -> PKDrawing {
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        var strokes: [PKStroke] = []
        let ink = PKInk(.pen, color: UIColor(red: 0.86, green: 0.25, blue: 0.23, alpha: 1.0))
        for path in shape.paths(in: rect) {
            let points = samplePoints(path)
            guard points.count >= 2 else { continue }
            let strokePoints: [PKStrokePoint] = points.enumerated().map { i, p in
                PKStrokePoint(location: p,
                              timeOffset: TimeInterval(i) * 0.01,
                              size: CGSize(width: 7, height: 7),
                              opacity: 1,
                              force: 1,
                              azimuth: 0,
                              altitude: 0)
            }
            let strokePath = PKStrokePath(controlPoints: strokePoints, creationDate: Date())
            strokes.append(PKStroke(ink: ink, path: strokePath, transform: .identity, mask: nil))
        }
        return PKDrawing(strokes: strokes)
    }

    /// 沿 UIBezierPath 采样控制点（直线取端点，曲线按 step 段细分）。
    private static func samplePoints(_ path: UIBezierPath, step: Int = 14) -> [CGPoint] {
        var pts: [CGPoint] = []
        var current = CGPoint.zero
        path.cgPath.applyWithBlock { elementRef in
            let e = elementRef.pointee
            switch e.type {
            case .moveToPoint:
                current = e.points[0]
                pts.append(current)
            case .addLineToPoint:
                current = e.points[0]
                pts.append(current)
            case .addCurveToPoint:
                let c1 = e.points[0], c2 = e.points[1], end = e.points[2]
                for i in 1...step {
                    let t = CGFloat(i) / CGFloat(step)
                    pts.append(cubic(current, c1, c2, end, t))
                }
                current = end
            case .addQuadCurveToPoint:
                let c = e.points[0], end = e.points[1]
                for i in 1...step {
                    let t = CGFloat(i) / CGFloat(step)
                    pts.append(quadratic(current, c, end, t))
                }
                current = end
            case .closeSubpath:
                break
            @unknown default:
                break
            }
        }
        return pts
    }

    private static func cubic(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint,
                              _ p3: CGPoint, _ t: CGFloat) -> CGPoint {
        let u = 1 - t
        return CGPoint(
            x: u*u*u*p0.x + 3*u*u*t*p1.x + 3*u*t*t*p2.x + t*t*t*p3.x,
            y: u*u*u*p0.y + 3*u*u*t*p1.y + 3*u*t*t*p2.y + t*t*t*p3.y
        )
    }

    private static func quadratic(_ p0: CGPoint, _ p1: CGPoint,
                                  _ p2: CGPoint, _ t: CGFloat) -> CGPoint {
        let u = 1 - t
        return CGPoint(
            x: u*u*p0.x + 2*u*t*p1.x + t*t*p2.x,
            y: u*u*p0.y + 2*u*t*p1.y + t*t*p2.y
        )
    }

    /// 纯 CoreGraphics 渲染笔迹缩略图并输出 PNG。
    /// 遍历每条 stroke 的控制点（应用其 transform），按 ink 颜色连成线。
    /// 不使用 PKDrawing.image —— 避开 PencilKit 对程序化/重建 stroke 渲染时的崩溃。
    static func renderThumbnailPNG(_ drawing: PKDrawing, maxSide: CGFloat = 120) -> Data? {
        let strokes = drawing.strokes
        guard !strokes.isEmpty else { return nil }

        // 先汇总所有控制点，求整体包围盒（应用每条 stroke 的 transform 到画布坐标）。
        var all: [CGPoint] = []
        for stroke in strokes {
            for p in stroke.path {
                all.append(p.location.applying(stroke.transform))
            }
        }
        guard !all.isEmpty else { return nil }

        var minX = CGFloat.infinity, minY = CGFloat.infinity
        var maxX = -CGFloat.infinity, maxY = -CGFloat.infinity
        for pt in all {
            minX = min(minX, pt.x); maxX = max(maxX, pt.x)
            minY = min(minY, pt.y); maxY = max(maxY, pt.y)
        }
        guard maxX > minX, maxY > minY else { return nil }

        let pad: CGFloat = 10
        let w = (maxX - minX) + pad * 2
        let h = (maxY - minY) + pad * 2
        let scale = min(maxSide / w, maxSide / h, 3)
        guard scale > 0 else { return nil }
        let size = CGSize(width: max(1, w * scale), height: max(1, h * scale))

        let format = UIGraphicsImageRendererFormat.default()
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let image = renderer.image { ctx in
            let c = ctx.cgContext
            c.scaleBy(x: scale, y: scale)
            c.translateBy(x: -minX + pad, y: -minY + pad)
            c.setLineCap(.round)
            c.setLineJoin(.round)
            for stroke in strokes {
                let pts = stroke.path.map { $0.location.applying(stroke.transform) }
                guard !pts.isEmpty else { continue }
                c.setStrokeColor(stroke.ink.color.cgColor)
                c.setFillColor(stroke.ink.color.cgColor)
                // 用第一个点的 size.width 作为线宽基准（签名笔迹粗细基本一致）。
                let lw = max(1.2, stroke.path.first?.size.width ?? 2)
                c.setLineWidth(lw)
                if pts.count == 1 {
                    c.fillEllipse(in: CGRect(x: pts[0].x - lw/2, y: pts[0].y - lw/2,
                                             width: lw, height: lw))
                } else {
                    c.move(to: pts[0])
                    for p in pts.dropFirst() { c.addLine(to: p) }
                    c.strokePath()
                }
            }
        }
        return image.pngData()
    }
}
