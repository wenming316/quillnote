import SwiftUI
import UIKit

/// 文档页/图片页的背景：等比铺满显示 PDF 页或图片，画在 PencilKit 画布下层。
/// 用 @State 缓存渲染结果，避免视图重算时重复解码 PDF/图片。
///
/// v3.01：PDF 是矢量素材，原先固定渲染成 1400px 位图，放大后可看到拉伸模糊。
/// 现按整页缩放档位动态提高渲染分辨率（PDF 页特有；图片页本就是原图不再重采样），
/// 后台渲染 + 档位量化避免手势过程中反复重绘，旧图保留到新图就绪防止闪白。
/// v3.02：档位上限由 4 档（5600px）提高到 6 档（8400px），配合缩放上限提升。
struct AssetPageBackground: View {
    let page: Page
    let store: DocumentStore
    /// 当前整页缩放倍率（由画布回传），用于按需提高 PDF 渲染分辨率。
    var zoomScale: CGFloat = 1
    @State private var image: UIImage?

    /// 把缩放量化到 1–6 档，只有跨档才重渲染，避免捏合过程中每帧重绘 PDF。
    /// 每档基准 1400px，最高 6 档=8400px（再高占用内存过多，收益有限）。
    /// Int 转换对正倍率即向下取整：1.0~1.9→1，2.0~2.9→2，…，≥6→6。
    private var renderLevel: Int {
        min(max(Int(zoomScale), 1), 6)
    }

    var body: some View {
        ZStack {
            Color.white
            if let image = self.image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            // 先用默认分辨率快速显示，随后按当前档位异步提升清晰度。
            if self.image == nil {
                self.image = self.store.backgroundImage(for: self.page)
            }
            self.renderHiRes()
        }
        .onChange(of: renderLevel) { _ in
            self.renderHiRes()
        }
    }

    /// 按档位在后台重渲染 PDF 页；图片页/空白页无需重采样。
    private func renderHiRes() {
        guard self.page.kind == .document else { return }
        let width: CGFloat = CGFloat(self.renderLevel) * 1400
        let page = self.page
        let store = self.store
        DispatchQueue.global(qos: .userInitiated).async {
            guard let rendered = store.backgroundImage(for: page, targetWidth: width) else { return }
            DispatchQueue.main.async {
                // 旧图一直显示到新图就绪，避免缩放时闪白；不清空 self.image。
                self.image = rendered
            }
        }
    }
}
