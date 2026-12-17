import SwiftUI

/// 正文纸型背景，纯 SwiftUI 绘制（无图片资源依赖）。画在画布下层。
struct PaperBackground: View {
    let template: String
    /// 网格/点阵间距（point）。
    var gridSpacing: CGFloat = 40
    /// 横格/日程行距（point）。
    var lineSpacing: CGFloat = 44
    /// 五线谱每组行距（point）。
    var musicSpacing: CGFloat = 12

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

    private func linedPaper(w: CGFloat, h: CGFloat) -> some View {
        let spacing: CGFloat = max(20, lineSpacing)
        return Path { path in
            var y = spacing
            while y < h {
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: w, y: y))
                y += spacing
            }
            // 左侧红色竖线（装订线）
            path.move(to: CGPoint(x: 48, y: 0))
            path.addLine(to: CGPoint(x: 48, y: h))
        }
        .stroke(lineColor, lineWidth: 1)
        .overlay(
            Path { path in
                path.move(to: CGPoint(x: 48, y: 0))
                path.addLine(to: CGPoint(x: 48, y: h))
            }
            .stroke(Color.red.opacity(0.25), lineWidth: 1)
        )
    }

    private func gridPaper(w: CGFloat, h: CGFloat) -> some View {
        let spacing: CGFloat = max(16, gridSpacing)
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
        let spacing: CGFloat = max(16, gridSpacing)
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
        let lineGap: CGFloat = max(6, musicSpacing)
        let groupHeight: CGFloat = lineGap * 10
        return Path { path in
            var top: CGFloat = 40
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
        let rowHeight: CGFloat = max(36, lineSpacing)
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
                path.move(to: CGPoint(x: 64, y: 0))
                path.addLine(to: CGPoint(x: 64, y: h))
            }
            .stroke(gridColor, lineWidth: 1)
        }
    }
}
