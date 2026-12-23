import SwiftUI
import UIKit

/// 系统分享面板包装：可把导出的 PDF 存储到「文件」、AirDrop、打印等。
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    var onFinish: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        vc.completionWithItemsHandler = { _, _, _, _ in
            context.coordinator.onFinish?()
        }
        // iPad 上必须指定锚点，否则 popover 崩溃。居中锚定到呈现视图。
        vc.popoverPresentationController?.sourceView = vc.view
        vc.popoverPresentationController?.sourceRect = CGRect(
            x: vc.view.bounds.midX, y: vc.view.bounds.midY, width: 1, height: 1
        )
        vc.popoverPresentationController?.permittedArrowDirections = []
        return vc
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}

    final class Coordinator: NSObject {
        let onFinish: (() -> Void)?
        init(onFinish: (() -> Void)?) { self.onFinish = onFinish }
    }
}
