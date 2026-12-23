import SwiftUI
import UniformTypeIdentifiers

/// 原生文档选择器包装。
/// 相比 SwiftUI 的 .fileImporter，UIKit 的 UIDocumentPickerViewController 在部分
/// 通过侧载(TrollStore)安装的 iOS 16.6 设备上更可靠；asCopy=true 让系统把用户选中的
/// 文件直接复制进 App 沙盒临时目录，返回可立即读取的普通 URL，彻底绕开 security-scope
/// 访问失败导致的“能选却读不到/无反应”问题。
struct DocumentPickerView: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    let onCancel: () -> Void
    /// 可选自定义类型；nil 用默认集合（文档/文本/数据）。字体导入可传 [.data]。
    var types: [UTType]? = nil

    /// public.data 覆盖所有普通文档（含 pdf/txt/docx/doc/图片），
    /// 动态加入 epub 容器类型以便在文件 App 中正确识别，失败也不影响 .data 兜底。
    static let contentTypes: [UTType] = {
        var types: [UTType] = [.pdf, .plainText, .data]
        if let epub = UTType("org.idpf.epub-container") { types.append(epub) }
        return types
    }()

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let vc = UIDocumentPickerViewController(
            forOpeningContentTypes: types ?? Self.contentTypes,
            asCopy: true
        )
        vc.delegate = context.coordinator
        vc.allowsMultipleSelection = false
        vc.modalPresentationStyle = .formSheet
        return vc
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        let onCancel: () -> Void

        init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController,
                            didPickDocumentsAt urls: [URL]) {
            if let url = urls.first { onPick(url) }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}
