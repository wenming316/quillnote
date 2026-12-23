import SwiftUI

/// 正文纸型背景，纯 SwiftUI 绘制（无图片资源依赖）。画在画布下层。
struct PaperBackground: View {
    let template: String
    /// 网格/点阵间距（逻辑 point）。
    var gridSpacing: CGFloat = 40
    /// 横格/日程行距（逻辑 point）。
    var lineSpacing: CGFloat = 44
    /// 五线谱每组行距（逻辑 point）。
    var musicSpacing: CGFloat = 12
    /// 显示缩放：屏幕可见版面高度 / 逻辑画布高度。
    /// v3.16：让屏幕横线密度与导出 PDF 完全一致（笔迹、底图、横线按同一比例对齐）。
    /// 默认 1 供设置页静态预览使用。
    var displayScale: CGFloat = 1

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            Group {
                switch template {
                case "lined":  linedPaper(w: w, h: h)
                case "grid":   gridPaper(w: w, h: h)
                case "dots":   dotsPaper(w: w, h: h)
                case "music":  musicPaper(w: w, h: h)
                case "agenda": agendaPaper(w: w, h: h)
                default:       Color.clear
                }
            }
            .frame(width: w, height: h)
        }
    }

    private var lineColor: Color { Color.blue.opacity(0.22) }
    private var gridColor: Color { Color.gray.opacity(0.28) }

    /// 逻辑间距换算到当前显示版面（与导出端 drawPaper 用同一逻辑值，再按 displayScale 缩放）。
    private func scaled(_ v: CGFloat) -> CGFloat { v * displayScale }

    private func linedPaper(w: CGFloat, h: CGFloat) -> some View {
        let spacing: CGFloat = scaled(max(20, lineSpacing))
        return Path { path in
            var y = spacing
            while y < h {
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: w, y: y))
                y += spacing
            }
            // 左侧红色竖线（装订线）
            let margin: CGFloat = scaled(48)
            path.move(to: CGPoint(x: margin, y: 0))
            path.addLine(to: CGPoint(x: margin, y: h))
        }
        .stroke(lineColor, lineWidth: 1)
        .overlay(
            Path { path in
                let margin: CGFloat = scaled(48)
                path.move(to: CGPoint(x: margin, y: 0))
                path.addLine(to: CGPoint(x: margin, y: h))
            }
            .stroke(Color.red.opacity(0.25), lineWidth: 1)
        )
    }

    private func gridPaper(w: CGFloat, h: CGFloat) -> some View {
        let spacing: CGFloat = scaled(max(16, gridSpacing))
        return Path { path in
            var x: CGFloat = 0
            while x <= w {
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: h))
                x += spacing
            }
            var y: CGFloat = 0
            while y <= h {
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: w, y: y))
                y += spacing
            }
        }
        .stroke(gridColor, lineWidth: 0.8)
    }

    private func dotsPaper(w: CGFloat, h: CGFloat) -> some View {
        let spacing: CGFloat = scaled(max(16, gridSpacing))
        return Path { path in
            var y = spacing
            while y < h {
                var x = spacing
                while x < w {
                    path.addEllipse(in: CGRect(x: x - 1.2, y: y - 1.2, width: 2.4, height: 2.4))
                    x += spacing
                }
                y += spacing
            }
        }
        .fill(gridColor)
    }

    private func musicPaper(w: CGFloat, h: CGFloat) -> some View {
        let lineGap: CGFloat = scaled(max(6, musicSpacing))
        let groupHeight: CGFloat = lineGap * 10
        return Path { path in
            var top: CGFloat = scaled(40)
            while top + lineGap * 4 < h {
                for i in 0..<5 {
                    let y = top + lineGap * CGFloat(i)
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: w, y: y))
                }
                top += groupHeight
            }
        }
        .stroke(gridColor, lineWidth: 1)
    }

    private func agendaPaper(w: CGFloat, h: CGFloat) -> some View {
        let rowHeight: CGFloat = scaled(max(36, lineSpacing))
        return ZStack(alignment: .leading) {
            Path { path in
                var y = rowHeight
                while y < h {
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: w, y: y))
                    y += rowHeight
                }
            }
            .stroke(lineColor, lineWidth: 1)
            Path { path in
                let margin: CGFloat = scaled(64)
                path.move(to: CGPoint(x: margin, y: 0))
                path.addLine(to: CGPoint(x: margin, y: h))
            }
            .stroke(gridColor, lineWidth: 1)
        }
    }
}
