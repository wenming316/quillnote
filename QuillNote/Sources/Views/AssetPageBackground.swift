import SwiftUI
import UIKit

/// 文档页/图片页的背景：等比铺满显示 PDF 页或图片，画在 PencilKit 画布下层。
/// 用 @State 缓存渲染结果，避免视图重算时重复解码 PDF/图片。
struct AssetPageBackground: View {
    let page: Page
    let store: DocumentStore
    @State private var image: UIImage?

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
            if self.image == nil {
                self.image = self.store.backgroundImage(for: self.page)
            }
        }
    }
}
