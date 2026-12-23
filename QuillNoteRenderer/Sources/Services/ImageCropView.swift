import SwiftUI
import UIKit

/// 图片编辑：捏合缩放 + 拖动 + 可移动/可缩放裁剪框 + 比例切换，确认后输出裁剪后的 UIImage。
/// 纯 UIKit 实现，兼容 iOS 16.6。
struct ImageCropView: UIViewControllerRepresentable {
    let image: UIImage
    let onConfirm: (UIImage) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onConfirm: onConfirm, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UINavigationController {
        let crop = ImageCropViewController(image: image)
        crop.delegate = context.coordinator
        let nav = UINavigationController(rootViewController: crop)
        nav.modalPresentationStyle = .fullScreen
        return nav
    }

    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {}

    final class Coordinator: NSObject, ImageCropViewControllerDelegate {
        let onConfirm: (UIImage) -> Void
        let onCancel: () -> Void

        init(onConfirm: @escaping (UIImage) -> Void, onCancel: @escaping () -> Void) {
            self.onConfirm = onConfirm
            self.onCancel = onCancel
        }

        func imageCropViewController(_ vc: ImageCropViewController, didConfirm image: UIImage) {
            onConfirm(image)
        }

        func imageCropViewControllerDidCancel(_ vc: ImageCropViewController) {
            onCancel()
        }
    }
}

protocol ImageCropViewControllerDelegate: AnyObject {
    func imageCropViewController(_ vc: ImageCropViewController, didConfirm image: UIImage)
    func imageCropViewControllerDidCancel(_ vc: ImageCropViewController)
}

/// 裁剪比例。
enum CropAspect: String, CaseIterable {
    case free, square, fourThree, sixteenNine

    /// nil 表示自由比例。
    var ratio: CGFloat? {
        switch self {
        case .free: return nil
        case .square: return 1
        case .fourThree: return 4.0 / 3.0
        case .sixteenNine: return 16.0 / 9.0
        }
    }

    var label: String {
        switch self {
        case .free: return String(localized: "自由")
        case .square: return String(localized: "正方形")
        case .fourThree: return "4:3"
        case .sixteenNine: return "16:9"
        }
    }
}

final class ImageCropViewController: UIViewController, UIScrollViewDelegate {
    weak var delegate: ImageCropViewControllerDelegate?

    private let sourceImage: UIImage
    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private var cropBox = CropBoxView()
    private var aspect: CropAspect = .free
    private var didLayout = false

    init(image: UIImage) {
        // 归一化为 .up，消除 EXIF 方向导致的像素坐标与显示坐标不一致。
        if image.imageOrientation == .up {
            self.sourceImage = image
        } else {
            let renderer = UIGraphicsImageRenderer(size: image.size)
            self.sourceImage = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: image.size))
            }
        }
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.black
        title = String(localized: "调整并裁剪")

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: String(localized: "取消"), style: .plain,
            target: self, action: #selector(cancelTapped)
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: String(localized: "完成"), style: .done,
            target: self, action: #selector(doneTapped)
        )

        let seg = UISegmentedControl(items: CropAspect.allCases.map { $0.label })
        seg.selectedSegmentIndex = 0
        seg.addTarget(self, action: #selector(aspectChanged(_:)), for: .valueChanged)
        navigationItem.titleView = seg

        // 滚动视图（捏合缩放 + 拖动图片）
        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.delegate = self
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 6
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.backgroundColor = .black
        view.addSubview(scrollView)

        imageView.image = sourceImage
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        scrollView.addSubview(imageView)

        // 裁剪框（可拖动 + 右下角手柄缩放）
        cropBox.backgroundColor = UIColor.clear
        view.addSubview(cropBox)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !didLayout, view.bounds.width > 0, view.bounds.height > 0 else { return }
        didLayout = true
        fitImage()
        resetCropBox()
    }

    private func fitImage() {
        let imgSize = sourceImage.size
        let bounds = scrollView.bounds.size
        guard imgSize.width > 0, imgSize.height > 0 else { return }
        let scale = min(bounds.width / imgSize.width, bounds.height / imgSize.height)
        let fit = CGSize(width: imgSize.width * scale, height: imgSize.height * scale)
        imageView.frame = CGRect(origin: .zero, size: fit)
        scrollView.contentSize = fit
        scrollView.zoomScale = 1
        scrollView.contentOffset = CGPoint(
            x: max(0, (fit.width - bounds.width) / 2),
            y: max(0, (fit.height - bounds.height) / 2)
        )
    }

    private func maxCropRect() -> CGRect {
        // 裁剪框活动范围略小于可视区域，留出边距。
        return view.bounds.insetBy(dx: 16, dy: 16)
    }

    private func resetCropBox() {
        let limit = maxCropRect()
        let side = min(limit.width, limit.height) * 0.85
        let frame = CGRect(
            x: limit.midX - side / 2,
            y: limit.midY - side / 2,
            width: side,
            height: side
        )
        cropBox.frame = frame
        cropBox.configure(aspect: aspect)
        if let ratio = aspect.ratio {
            apply(ratio: ratio, to: frame)
        }
    }

    private func apply(ratio: CGFloat, to frame: CGRect) {
        var f = frame
        if f.width / f.height > ratio {
            f.size.width = f.height * ratio
        } else {
            f.size.height = f.width / ratio
        }
        let limit = maxCropRect()
        f.origin.x = max(limit.minX, min(f.origin.x, limit.maxX - f.width))
        f.origin.y = max(limit.minY, min(f.origin.y, limit.maxY - f.height))
        cropBox.frame = f
    }

    @objc private func aspectChanged(_ seg: UISegmentedControl) {
        aspect = CropAspect.allCases[seg.selectedSegmentIndex]
        cropBox.configure(aspect: aspect)
        if let ratio = aspect.ratio {
            apply(ratio: ratio, to: cropBox.frame)
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    @objc private func cancelTapped() {
        delegate?.imageCropViewControllerDidCancel(self)
    }

    @objc private func doneTapped() {
        // 裁剪框先转换到 imageView 的「适配尺寸」坐标系（含缩放/平移），
        // 再按比例换算到原图像素坐标——直接拿适配坐标裁会偏移。
        let rectInFit = imageView.convert(cropBox.frame, from: view)
        let fitSize = imageView.bounds.size
        let imgSize = sourceImage.size
        guard fitSize.width > 0, fitSize.height > 0 else {
            delegate?.imageCropViewController(self, didConfirm: sourceImage)
            return
        }
        let sx = imgSize.width / fitSize.width
        let sy = imgSize.height / fitSize.height
        let pixelRect = CGRect(
            x: rectInFit.minX * sx,
            y: rectInFit.minY * sy,
            width: rectInFit.width * sx,
            height: rectInFit.height * sy
        )
        let bounds = CGRect(origin: .zero, size: imgSize)
        let cropRect = pixelRect.intersection(bounds).integral
        guard cropRect.width > 4, cropRect.height > 4,
              let cg = sourceImage.cgImage?.cropping(to: cropRect) else {
            delegate?.imageCropViewController(self, didConfirm: sourceImage)
            return
        }
        let cropped = UIImage(cgImage: cg, scale: sourceImage.scale,
                              orientation: sourceImage.imageOrientation)
        delegate?.imageCropViewController(self, didConfirm: cropped)
    }
}

/// 裁剪框：半透明遮罩 + 四角边线 + 右下角缩放手柄，支持整体拖动与手柄缩放。
final class CropBoxView: UIView {
    private let border = UIView()
    private let handle = UIView()
    private var aspect: CropAspect = .free
    private var panStart: CGRect = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        border.layer.borderColor = UIColor.white.cgColor
        border.layer.borderWidth = 2
        border.backgroundColor = .clear
        border.frame = bounds
        border.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(border)

        // 四角小角标，提升可见性。
        for corner in ["tl", "tr", "bl", "br"] {
            let c = UIView()
            c.backgroundColor = .white
            c.layer.cornerRadius = 2
            let size: CGFloat = 12
            switch corner {
            case "tl": c.frame = CGRect(x: 0, y: 0, width: size, height: size)
            case "tr": c.frame = CGRect(x: bounds.width - size, y: 0, width: size, height: size)
            case "bl": c.frame = CGRect(x: 0, y: bounds.height - size, width: size, height: size)
            default: c.frame = CGRect(x: bounds.width - size, y: bounds.height - size, width: size, height: size)
            }
            c.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin,
                                  .flexibleTopMargin, .flexibleBottomMargin]
            border.addSubview(c)
        }

        handle.backgroundColor = UIColor.white.withAlphaComponent(0.9)
        handle.layer.cornerRadius = 4
        handle.frame = CGRect(x: bounds.width - 16, y: bounds.height - 16, width: 22, height: 22)
        handle.autoresizingMask = [.flexibleLeftMargin, .flexibleTopMargin]
        addSubview(handle)

        let move = UIPanGestureRecognizer(target: self, action: #selector(moveBox(_:)))
        addGestureRecognizer(move)
        let resize = UIPanGestureRecognizer(target: self, action: #selector(resizeBox(_:)))
        handle.addGestureRecognizer(resize)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(aspect: CropAspect) {
        self.aspect = aspect
    }

    @objc private func moveBox(_ gesture: UIPanGestureRecognizer) {
        guard let container = superview else { return }
        let t = gesture.translation(in: container)
        gesture.setTranslation(.zero, in: container)
        let limit = container.bounds.insetBy(dx: 16, dy: 16)
        var f = frame
        f.origin.x = max(limit.minX, min(f.origin.x + t.x, limit.maxX - f.width))
        f.origin.y = max(limit.minY, min(f.origin.y + t.y, limit.maxY - f.height))
        frame = f
    }

    @objc private func resizeBox(_ gesture: UIPanGestureRecognizer) {
        guard let container = superview else { return }
        if gesture.state == .began { panStart = frame }
        let t = gesture.translation(in: container)
        let limit = container.bounds.insetBy(dx: 16, dy: 16)
        let minSide: CGFloat = 80
        var f = panStart
        let newW = max(minSide, min(f.width + t.x, limit.maxX - f.origin.x))
        let newH = max(minSide, min(f.height + t.y, limit.maxY - f.origin.y))
        if let ratio = aspect.ratio {
            let useW = newW / newH > ratio
            f.size.width = useW ? newW : newH * ratio
            f.size.height = useW ? newW / ratio : newH
        } else {
            f.size.width = newW
            f.size.height = newH
        }
        f.size.width = min(f.size.width, limit.maxX - f.origin.x)
        f.size.height = min(f.size.height, limit.maxY - f.origin.y)
        frame = f
    }
}
