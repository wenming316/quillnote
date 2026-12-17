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

    /// 生成缩略图，供图案/签名库网格预览。
    static func thumbnail(_ drawing: PKDrawing, max: CGFloat = 120) -> UIImage? {
        let b = drawing.bounds
        guard b.width > 1, b.height > 1 else { return nil }
        let from = b.insetBy(dx: -12, dy: -12)
        let scale = min(max / from.width, max / from.height, 2)
        return drawing.image(from: from, scale: scale)
    }
}
