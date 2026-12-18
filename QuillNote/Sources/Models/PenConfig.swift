import Foundation
import UIKit
import PencilKit

/// 画笔配置：手持工具（手形/橡皮/套索）+ 笔架（多支可自定义的书写笔）。
///
/// v2.64 移植自 owluna-notes 的笔架系统：
///  - 7 种 PencilKit 原生笔型（钢笔/针管笔/书法钢笔/铅笔/马克笔/蜡笔/水彩），
///    其中针管笔/书法笔/蜡笔/水彩为 iOS 17+，旧系统自动过滤，避免加载崩溃。
///  - 每支笔 = 笔型 + 颜色(RGBA) + 宽度 + 透明度，持久化在 UserDefaults，跨启动保留。
///  - makeTool() 按当前笔生成 PKInkingTool；手形由画布 drawingPolicy 控制，橡皮用 bitmap 局部擦除。
struct PenConfig: Equatable {
    /// 手持工具：手形浏览 / 橡皮 / 书写笔（具体笔由笔架选中项决定）。
    enum Mode: String, CaseIterable, Identifiable {
        case hand, pen, eraser

        var id: String { rawValue }
        var displayName: String {
            switch self {
            case .hand:   return String(localized: "手形")
            case .pen:    return String(localized: "书写")
            case .eraser: return String(localized: "橡皮")
            }
        }
        var symbol: String {
            switch self {
            case .hand:   return "hand.raised"
            case .pen:    return "pencil.tip"
            case .eraser: return "eraser"
            }
        }
    }

    /// 兼容旧字段：工具种类（供仍引用 .kind 的代码与旧存档过渡）。
    /// 新逻辑以 mode + 笔架为准。
    enum Kind: String, CaseIterable, Identifiable {
        case hand, pencil, pen, brush, marker, eraser

        var id: String { rawValue }
        var displayName: String {
            switch self {
            case .hand:   return String(localized: "手形")
            case .pencil: return String(localized: "铅笔")
            case .pen:    return String(localized: "钢笔")
            case .brush:  return String(localized: "毛笔")
            case .marker: return String(localized: "软笔")
            case .eraser: return String(localized: "橡皮")
            }
        }
        var symbol: String {
            switch self {
            case .hand:   return "hand.raised"
            case .pencil: return "pencil"
            case .pen:    return "pencil.tip"
            case .brush:  return "paintbrush"
            case .marker: return "highlighter"
            case .eraser: return "eraser"
            }
        }
    }

    // MARK: - 状态

    var mode: Mode = .hand
    /// 兼容旧字段：默认手形（打开笔记不误画）。
    var kind: Kind = .hand
    /// 笔架（ObservableObject，视图通过 @ObservedObject 单独持有）。
    /// 这里只存选中笔的 id，真正数据由 PenShelf 管理。
    var selectedPenID: UUID

    init(selectedPenID: UUID = PenShelf.defaults.pens.first?.id ?? UUID()) {
        self.selectedPenID = selectedPenID
    }

    /// 当前使用的手持工具是否为空浏览态。
    var isHand: Bool { mode == .hand || kind == .hand }
    var isEraser: Bool { mode == .eraser || kind == .eraser }

    /// 由笔架取当前笔（若选中项已删除，回退第一支）。
    func currentPen(in shelf: PenShelf) -> PenPreset? {
        shelf.pen(id: selectedPenID) ?? shelf.pens.first
    }

    /// 根据配置构造 PencilKit 工具。手形/橡皮由画布单独处理，这里返回书写笔工具。
    func makeTool(shelf: PenShelf) -> PKTool {
        if isEraser { return PKEraserTool(.bitmap) }
        guard let pen = currentPen(in: shelf), let ink = pen.ink.inkType else {
            return PKInkingTool(.pen, color: .black, width: 2)
        }
        return PKInkingTool(ink, color: pen.uiColor, width: pen.clampedWidth)
    }

    /// 兼容旧调用：从笔架默认笔生成工具。
    func makeTool() -> PKTool { makeTool(shelf: PenShelf.defaults) }

    /// 当前工具的指纹：用于画布判断是否需要重新应用工具。
    /// 改动笔的颜色/宽度/笔型后指纹变化，画布据此换笔。
    func toolFingerprint() -> String {
        if isHand { return "hand" }
        if isEraser { return "eraser" }
        guard let pen = currentPen(in: PenShelf.defaults) else { return "none" }
        return "pen-\(pen.ink.rawValue)-\(pen.color)-\(pen.width)"
    }
}

// MARK: - 笔型

/// 7 种 PencilKit 原生笔型。用字符串 rawValue 存储，未识别/旧系统不支持的笔型自动跳过。
enum InkKind: String, CaseIterable, Identifiable, Codable {
    case pen           // 钢笔
    case monoline      // 针管笔（iOS 17+）
    case fountainPen   // 书法钢笔（iOS 17+）
    case pencil        // 铅笔
    case marker        // 马克笔 / 荧光笔
    case crayon        // 蜡笔（iOS 17+）
    case watercolor    // 水彩 / 毛笔感（iOS 17+）

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .pen:         return String(localized: "钢笔")
        case .monoline:    return String(localized: "针管笔")
        case .fountainPen: return String(localized: "书法笔")
        case .pencil:      return String(localized: "铅笔")
        case .marker:      return String(localized: "荧光笔")
        case .crayon:      return String(localized: "蜡笔")
        case .watercolor:  return String(localized: "水彩笔")
        }
    }

    var symbol: String {
        switch self {
        case .pen:         return "pencil.tip"
        case .monoline:    return "pencil.line"
        case .fountainPen: return "paintbrush.pointed"
        case .pencil:      return "pencil"
        case .marker:      return "highlighter"
        case .crayon:      return "scribble"
        case .watercolor:  return "paintbrush"
        }
    }

    /// 当前系统是否可用（针管笔/书法笔/蜡笔/水彩为 iOS 17+）。
    var isAvailable: Bool {
        switch self {
        case .monoline, .fountainPen, .crayon, .watercolor:
            if #available(iOS 17.0, *) { return true }
            return false
        default:
            return true
        }
    }

    /// 对应的 PencilKit 笔型；旧系统不支持则 nil。
    var inkType: PKInkingTool.InkType? {
        switch self {
        case .pen:         return .pen
        case .pencil:      return .pencil
        case .marker:      return .marker
        case .monoline:
            if #available(iOS 17.0, *) { return .monoline }
            return nil
        case .fountainPen:
            if #available(iOS 17.0, *) { return .fountainPen }
            return nil
        case .crayon:
            if #available(iOS 17.0, *) { return .crayon }
            return nil
        case .watercolor:
            if #available(iOS 17.0, *) { return .watercolor }
            return nil
        }
    }

    /// 按系统可用性过滤后的可选笔型列表。
    static var availableCases: [InkKind] { allCases.filter { $0.isAvailable } }

    /// 该笔型的默认宽度。
    var defaultWidth: CGFloat {
        switch self {
        case .marker:     return 20   // 荧光笔宽头
        case .watercolor: return 18
        case .crayon:     return 8
        case .monoline:   return 2
        case .fountainPen: return 4
        default:          return 3
        }
    }
}

// MARK: - 笔预设

/// 一支笔：笔型 + 颜色(RGBA 各一字节) + 宽度(point) + 透明度(0.1~1)。
struct PenPreset: Codable, Identifiable, Equatable {
    var id: UUID
    var ink: InkKind
    /// RGBA 打包：高 24 位 RGB，低 8 位 alpha。
    var color: UInt32
    var width: Double

    init(id: UUID = UUID(), ink: InkKind, color: UInt32, width: Double) {
        self.id = id
        self.ink = ink
        self.color = color
        self.width = width
    }

    /// 该笔型当前系统是否可用。
    var isAvailable: Bool { ink.isAvailable && ink.inkType != nil }

    var tint: UInt32 { color | 0xFF }
    var opacity: Double {
        get { Double(color & 0xFF) / 255 }
        set { color = (color & 0xFFFF_FF00) | UInt32((min(max(newValue, 0.1), 1) * 255).rounded()) }
    }
    var opacityName: String { opacity.formatted(.percent.precision(.fractionLength(0))) }

    var uiColor: UIColor {
        UIColor(red: CGFloat(color >> 24 & 0xFF) / 255,
                green: CGFloat(color >> 16 & 0xFF) / 255,
                blue: CGFloat(color >> 8 & 0xFF) / 255,
                alpha: CGFloat(color & 0xFF) / 255)
    }

    /// 把宽度限制在该笔型的合法区间（PencilKit 对某些笔型有下限，过细会画不出）。
    var clampedWidth: CGFloat {
        guard let inkType = ink.inkType else { return max(1, width) }
        let range = inkType.validWidthRange
        var lo = Double(range.lowerBound)
        // 针管笔允许更细（用 rawValue 判断，避免在 iOS16 部署目标下直接引用 iOS17 枚举 case 触发编译错误）。
        if ink.rawValue == "monoline" { lo = min(lo, 0.25) }
        return CGFloat(min(max(width, lo), Double(range.upperBound)))
    }

    /// 换颜色但保留透明度。
    mutating func setTint(_ tint: UInt32) { color = (tint & 0xFFFF_FF00) | (color & 0xFF) }

    static func bytes(of color: UIColor) -> UInt32 {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)).getRed(&r, green: &g, blue: &b, alpha: &a)
        func byte(_ v: CGFloat) -> UInt32 { UInt32((min(max(v, 0), 1) * 255).rounded()) }
        return byte(r) << 24 | byte(g) << 16 | byte(b) << 8 | byte(a)
    }

    static func == (lhs: PenPreset, rhs: PenPreset) -> Bool {
        lhs.id == rhs.id && lhs.ink == rhs.ink && lhs.color == rhs.color && abs(lhs.width - rhs.width) < 0.01
    }
}

// MARK: - 笔架

/// 笔架：一组持久化的笔，存于 UserDefaults。默认 5 支，最多 8 支。
final class PenShelf: ObservableObject {
    @Published private(set) var pens: [PenPreset]

    private let defaults: UserDefaults?
    private let storageKey = "qn.penShelf.v2"
    static let limit = 8

    /// 单例（App 全局共用一支笔架）。
    static let defaults = PenShelf()

    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        if let data = defaults?.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([PenPreset].self, from: data),
           !decoded.isEmpty {
            self.pens = decoded
        } else {
            self.pens = Self.starterPens
        }
    }

    /// 默认 5 支笔：黑色钢笔、蓝色钢笔、红色荧光笔、铅笔、水彩毛笔（旧系统过滤水彩）。
    static var starterPens: [PenPreset] {
        var result: [PenPreset] = [
            PenPreset(ink: .pen,    color: 0x1C1C_1EFF, width: 3),
            PenPreset(ink: .pen,    color: 0x007A_FFFF, width: 3),
            PenPreset(ink: .marker, color: 0xFF3B_3080, width: 20),
            PenPreset(ink: .pencil, color: 0x3A3A_3CFF, width: 4)
        ]
        if #available(iOS 17.0, *) {
            result.append(PenPreset(ink: .watercolor, color: 0xAF52_DE80, width: 18))
        }
        return result
    }

    func pen(id: UUID) -> PenPreset? { pens.first { $0.id == id } }

    @discardableResult
    func add(_ pen: PenPreset) -> Bool {
        guard pens.count < Self.limit, !pens.contains(pen) else { return false }
        pens.append(pen)
        save()
        return true
    }

    /// 复制一支笔并换成下一个未使用的颜色，返回新笔 id。
    @discardableResult
    func duplicate(_ id: UUID) -> UUID? {
        guard let base = pen(id: id), pens.count < Self.limit else { return nil }
        let taken = Set(pens.filter { $0.ink == base.ink }.map(\.tint))
        let tint = Self.palette.first { !taken.contains($0) } ?? Self.palette.first ?? 0x1C1C_1EFF
        var next = PenPreset(ink: base.ink, color: tint, width: base.width)
        next.opacity = base.opacity
        guard add(next) else { return nil }
        return next.id
    }

    func update(_ pen: PenPreset) {
        guard let idx = pens.firstIndex(where: { $0.id == pen.id }) else { return }
        var fixed = pen
        fixed.id = pen.id
        pens[idx] = fixed
        save()
    }

    func remove(_ id: UUID) {
        guard pens.count > 1 else { return } // 至少留一支
        pens.removeAll { $0.id == id }
        save()
    }

    func reset() {
        pens = Self.starterPens
        save()
    }

    private func save() {
        guard let defaults, let data = try? JSONEncoder().encode(pens) else { return }
        defaults.set(data, forKey: storageKey)
    }

    static let palette: [UInt32] = [
        0x1C1C_1EFF, 0x6E6E_73FF, 0x7A52_30FF, 0xC945_2FFF, 0xE07A_1FFF, 0xE8B0_23FF,
        0x2F8F_4EFF, 0x1F8A_8AFF, 0x2747_B8FF, 0x3D8F_D9FF, 0x7A3E_9DFF, 0xD957_8CFF,
        0xFFD4_26FF, 0x7ED9_8BFF, 0xFF8F_B8FF, 0x7CC4_FFFF
    ]
}

// MARK: - 笔锋 / 压感（兼容旧 UI）

/// 笔锋：映射到宽度倍率，供旧工具栏过渡使用。
enum Nib: String, CaseIterable, Identifiable {
    case fine, medium, broad
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .fine:   return String(localized: "尖锋")
        case .medium: return String(localized: "中锋")
        case .broad:  return String(localized: "扁锋")
        }
    }
    var widthFactor: CGFloat {
        switch self {
        case .fine:   return 0.6
        case .medium: return 1.0
        case .broad:  return 1.8
        }
    }
}

/// 压感（兼容旧 UI）。原生 PencilKit 的 pen/pencil/fountainPen/watercolor 均响应力度。
enum Pressure: String, CaseIterable, Identifiable {
    case off, on
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .off: return String(localized: "关")
        case .on:  return String(localized: "开")
        }
    }
}

/// 调色板颜色项（兼容旧 UI）。
struct InkColorOption: Identifiable, Equatable {
    let name: String
    let hex: String
    var id: String { hex }
}

enum InkPalette {
    static let colors: [InkColorOption] = [
        InkColorOption(name: "黑", hex: "#1C1C1E"),
        InkColorOption(name: "蓝", hex: "#007AFF"),
        InkColorOption(name: "红", hex: "#FF3B30"),
        InkColorOption(name: "绿", hex: "#34C759"),
        InkColorOption(name: "橙", hex: "#FF9500"),
        InkColorOption(name: "紫", hex: "#AF52DE"),
        InkColorOption(name: "棕", hex: "#8E5A3C"),
        InkColorOption(name: "灰", hex: "#8E8E93")
    ]
    static let widths: [CGFloat] = [2, 4, 8, 14, 20]
}

// MARK: - UIColor 十六进制便捷构造
extension UIColor {
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let value = UInt32(s, radix: 16) else { return nil }
        let r = CGFloat((value >> 16) & 0xFF) / 255
        let g = CGFloat((value >> 8) & 0xFF) / 255
        let b = CGFloat(value & 0xFF) / 255
        self.init(red: r, green: g, blue: b, alpha: 1)
    }
}
