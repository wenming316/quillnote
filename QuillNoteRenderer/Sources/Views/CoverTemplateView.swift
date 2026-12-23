import SwiftUI

/// 笔记本封面渲染：封面样式 + 配色 + 标题。纯 SwiftUI 绘制，无图片资源依赖，
/// 复用于书架卡片与模板预览；彻底避开程序化笔迹渲染导致的闪退。
struct CoverTemplateView: View {
    let cover: String
    let palette: String
    let title: String
    /// 预览小图可传 false 隐藏标题文字。
    var showsTitle: Bool = true

    private var style: CoverTemplate { CoverTemplate(rawValue: cover) ?? .classic }
    private var pal: CoverPalette { CoverPalette(rawValue: palette) ?? .navy }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack {
                background(w: w, h: h)
                texture(w: w, h: h, style: style)
                if showsTitle {
                    titleBlock(w: w, h: h, style: style)
                }
            }
            .clipped()
        }
    }

    // MARK: - 背景

    @ViewBuilder
    private func background(w: CGFloat, h: CGFloat) -> some View {
        switch style {
        case .leather:
            LinearGradient(colors: [pal.base, pal.deep],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        case .linen:
            pal.base
        case .minimal:
            pal.light.opacity(0.55)
        default: // classic
            LinearGradient(colors: [pal.base, pal.deep],
                           startPoint: .top, endPoint: .bottom)
        }
    }

    // MARK: - 纹理 / 装饰

    @ViewBuilder
    private func texture(w: CGFloat, h: CGFloat, style: CoverTemplate) -> some View {
        switch style {
        case .classic:
            // 内外双线描边 + 中部装饰横线
            GeometryReader { _ in
                RoundedRectangle(cornerRadius: 8)
                    .stroke(pal.light.opacity(0.75), lineWidth: 1.5)
                    .padding(max(8, w * 0.06))
                RoundedRectangle(cornerRadius: 4)
                    .stroke(pal.light.opacity(0.35), lineWidth: 0.8)
                    .padding(max(14, w * 0.11))
            }
        case .leather:
            // 深底 + 菱形角装饰 + 烫金标签框
            GeometryReader { _ in
                RoundedRectangle(cornerRadius: 10)
                    .stroke(pal.light.opacity(0.45), lineWidth: 2)
                    .padding(max(9, w * 0.07))
                RoundedRectangle(cornerRadius: 6)
                    .fill(pal.light.opacity(0.14))
                    .frame(height: max(24, h * 0.16))
                    .padding(.horizontal, w * 0.16)
                    .padding(.top, h * 0.24)
            }
        case .linen:
            // 布纹：交叉细线 + 中央浅色标签
            linenWeave(w: w, h: h)
            GeometryReader { _ in
                RoundedRectangle(cornerRadius: 4)
                    .fill(pal.light.opacity(0.32))
                    .frame(height: max(20, h * 0.14))
                    .padding(.horizontal, w * 0.14)
                    .frame(maxHeight: .infinity, alignment: .center)
            }
        case .minimal:
            // 极简：左侧竖色条 + 细横线
            GeometryReader { _ in
                Rectangle()
                    .fill(pal.base)
                    .frame(width: max(4, w * 0.025))
                VStack {
                    Spacer()
                    Rectangle()
                        .fill(pal.base.opacity(0.55))
                        .frame(height: 1)
                        .padding(.horizontal, w * 0.12)
                    Spacer().frame(height: h * 0.12)
                }
            }
        }
    }

    private func linenWeave(w: CGFloat, h: CGFloat) -> some View {
        let step: CGFloat = 12
        return Path { path in
            var x: CGFloat = 0
            while x <= w {
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: h))
                x += step
            }
            var y: CGFloat = 0
            while y <= h {
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: w, y: y))
                y += step
            }
        }
        .stroke(pal.deep.opacity(0.13), lineWidth: 0.6)
    }

    // MARK: - 标题

    @ViewBuilder
    private func titleBlock(w: CGFloat, h: CGFloat, style: CoverTemplate) -> some View {
        let titleColor: Color = (style == .minimal) ? pal.base : .white
        let fontSize: CGFloat = max(11, min(w * 0.13, h * 0.11))
        VStack(spacing: max(4, h * 0.02)) {
            Image(systemName: "book.closed.fill")
                .font(.system(size: fontSize * 1.1))
                .foregroundStyle(titleColor.opacity(0.85))
            Text(title.isEmpty ? String(localized: "未命名笔记本") : title)
                .font(.system(size: fontSize, weight: .semibold))
                .foregroundStyle(titleColor)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .minimumScaleFactor(0.7)
            if style != .minimal {
                Rectangle()
                    .fill(titleColor.opacity(0.7))
                    .frame(width: w * 0.28, height: 1)
            }
        }
        .padding(.horizontal, max(10, w * 0.1))
        .shadow(radius: style == .minimal ? 0 : 1)
    }
}

/// 封面模板预览小卡（模板选择器用）。
struct CoverTemplatePreview: View {
    let template: NotebookTemplate
    var body: some View {
        CoverTemplateView(cover: template.cover, palette: template.palette,
                          title: template.name, showsTitle: false)
    }
}
