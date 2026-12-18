import SwiftUI
import PencilKit

/// 一支笔在笔架上的笔迹样本：用 PencilKit 原生渲染该笔型的真实笔迹效果，
/// 移植自 owluna-notes 的 InkSample。按笔型呈现不同的粗细/浓淡/笔锋变化，
/// 让用户在工具栏上一眼看出每支笔写出来是什么样。
enum InkSample {
    static let size = CGSize(width: 76, height: 34)
    private static let steps = 10
    private static var cache: [String: UIImage] = [:]

    private struct Nib {
        var least: CGFloat
        var most: CGFloat
        var opacity: CGFloat = 1
        var swell = Swell.none
    }
    private enum Swell { case none, ends, down }

    private static func nib(of ink: InkKind) -> Nib {
        switch ink {
        case .pen:         return Nib(least: 3, most: 10, swell: .ends)
        case .monoline:    return Nib(least: 2.6, most: 6.5)
        case .fountainPen: return Nib(least: 4.5, most: 11, swell: .down)
        case .pencil:      return Nib(least: 2, most: 6, swell: .ends)
        case .marker:      return Nib(least: 5, most: 15)
        case .crayon:      return Nib(least: 3.5, most: 10, swell: .ends)
        case .watercolor:  return Nib(least: 3.5, most: 11, opacity: 0.6, swell: .ends)
        }
    }

    /// 生成笔迹样本图（黑色，可用 template 渲染模式上色）。
    /// breadth 0~1 控制笔画粗细。旧系统不支持的笔型返回 nil。
    static func image(of ink: InkKind, breadth: Double = 0.35) -> UIImage? {
        guard let inkType = ink.inkType else { return nil }
        let step = Int((min(max(breadth, 0), 1) * Double(steps)).rounded())
        let key = "\(ink.rawValue)-\(step)"
        if let cached = cache[key] { return cached }

        let spec = nib(of: ink)
        let points = makePoints(nib: spec, breadth: CGFloat(step) / CGFloat(steps))
        let stroke = PKStroke(ink: PKInk(inkType, color: .black),
                              path: PKStrokePath(controlPoints: points, creationDate: .distantPast))
        var result: UIImage?
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            result = PKDrawing(strokes: [stroke]).image(from: CGRect(origin: .zero, size: size), scale: 3)
        }
        if let result { cache[key] = result }
        return result
    }

    private static func makePoints(nib: Nib, breadth: CGFloat) -> [PKStrokePoint] {
        let count = 64
        let broad = nib.least + (nib.most - nib.least) * breadth
        return (0...count).map { index in
            let along = CGFloat(index) / CGFloat(count)
            let turn = along * .pi * 4.5
            let ends = min(1, min(along, 1 - along) * 7)
            let width: CGFloat = switch nib.swell {
            case .none:  broad
            case .ends:  max(broad * (0.6 + 0.4 * ends), min(broad, 2.4))
            case .down:  max(broad * max(0, -cos(turn)) * (0.4 + 0.6 * ends), 2.6)
            }
            return PKStrokePoint(
                location: CGPoint(x: 6 + (size.width - 12) * along,
                                  y: size.height / 2 - (size.height / 2 - 5 - 2 * along) * sin(turn)),
                timeOffset: TimeInterval(along),
                size: CGSize(width: width, height: width),
                opacity: nib.opacity, force: 1, azimuth: 0, altitude: .pi / 2
            )
        }
    }
}

/// 笔架上的一支笔：真实笔迹样本着笔的颜色，选中描边高亮；长按弹出设置。
struct PenSampleView: View {
    let pen: PenPreset
    let selected: Bool
    let onSelect: () -> Void
    let onLongPress: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 2) {
                if let img = InkSample.image(of: pen.ink, breadth: penSampleBreadth(pen)) {
                    Image(uiImage: img)
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: InkSample.size.width, height: InkSample.size.height)
                        .foregroundStyle(pen.uiColor)
                } else {
                    Image(systemName: pen.ink.symbol)
                        .font(.system(size: 20))
                        .foregroundStyle(pen.uiColor)
                        .frame(width: InkSample.size.width, height: InkSample.size.height)
                }
                Text(pen.ink.displayName)
                    .font(.system(size: 9))
                    .lineLimit(1)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
            }
            .frame(width: 70, height: 58)
            .background(selected ? Color.accentColor.opacity(0.16) : Color.clear)
            .cornerRadius(8)
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 1.5)
            }
        }
        .buttonStyle(.plain)
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in onLongPress() })
        .accessibilityLabel("\(pen.ink.displayName)，\(pen.opacityName)")
    }

    private func penSampleBreadth(_ pen: PenPreset) -> Double {
        let w = pen.width
        switch pen.ink {
        case .marker, .watercolor: return min(1, max(0, (w - 8) / 26))
        case .monoline: return min(1, max(0, (w - 1) / 6))
        default: return min(1, max(0, (w - 1) / 16))
        }
    }
}

extension PenPreset {
    var opacityName: String { opacity.formatted(.percent.precision(.fractionLength(0))) }
}
