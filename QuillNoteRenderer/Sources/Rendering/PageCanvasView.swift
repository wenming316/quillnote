import SwiftUI
import UIKit
import PencilKit

/// SwiftUI 包装：一页 = 一个 PageViewportView（页面点坐标直存 + 整页等比 transform）。
/// 使用 `.id("\(page.id)|\(page.sourceFile ?? "")")` 保证换页 / 固化切底图时重建。
struct PageCanvasView: UIViewRepresentable {
    let pageID: UUID
    let logicalSize: CGSize
    let config: PenConfig
    let bridge: CanvasBridge
    let systemToolMode: Bool
    let lassoActive: Bool
    let resetZoomToken: Int
    let backgroundTemplate: String
    let gridSpacing: CGFloat
    let lineSpacing: CGFloat
    let backgroundImage: UIImage?
    /// 页面点坐标初始笔迹（从 InkStore 原样读取）
    let loadDrawing: () -> PKDrawing
    /// 纯文件落盘（编辑期与销毁期都调用，不触碰 SwiftUI 状态）
    let onPersist: (PKDrawing) -> Void
    /// 编辑期笔画变化（缩略图失效）
    let onInkChanged: (UUID) -> Void
    /// 视口几何变化（绝对缩放 + 页面左上角在视口坐标）
    let onZoom: (CGFloat, CGPoint) -> Void
    /// 缩放档位（1...6，相对整页 fit）
    let onZoomLevel: (Int) -> Void
    /// 整页状态下的双指/单指横滑翻页
    let onPageSwipe: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var lastPen: PenConfig?
        var lastSystemMode = false
        var lastLasso = false
        var lastResetToken = 0
        var lastTemplate = ""
        var lastGrid: CGFloat = -1
        var lastLine: CGFloat = -1
        var lastBackground: UIImage?
    }

    func makeUIView(context: Context) -> PageViewportView {
        let view = PageViewportView(pageID: pageID, logicalSize: logicalSize)
        let coord = context.coordinator

        view.onPersist = onPersist
        view.onInkChanged = onInkChanged
        view.onZoom = onZoom
        view.onZoomLevel = onZoomLevel
        view.onPageSwipe = onPageSwipe

        view.configureBackground(template: backgroundTemplate, gridSpacing: gridSpacing,
                                 lineSpacing: lineSpacing, image: backgroundImage)
        view.setDrawing(loadDrawing())
        view.bridge = bridge
        bridge.saveHook = onPersist
        // 新架构下笔迹与套索/图案都在页面点坐标里工作：
        // 供插入图案/签名定位使用的“当前画布尺寸”就是页面逻辑尺寸。
        bridge.currentDisplaySize = logicalSize
        bridge.attach(view.canvas, pageID: pageID)
        view.applyInteraction(pen: config, systemToolMode: systemToolMode, lassoActive: lassoActive)

        coord.lastPen = config
        coord.lastSystemMode = systemToolMode
        coord.lastLasso = lassoActive
        coord.lastResetToken = resetZoomToken
        coord.lastTemplate = backgroundTemplate
        coord.lastGrid = gridSpacing
        coord.lastLine = lineSpacing
        coord.lastBackground = backgroundImage
        return view
    }

    func updateUIView(_ view: PageViewportView, context: Context) {
        let coord = context.coordinator

        // 回调每次刷新为最新闭包（闭包内只做文件 IO / 状态绑定）
        view.onPersist = onPersist
        view.onInkChanged = onInkChanged
        view.onZoom = onZoom
        view.onZoomLevel = onZoomLevel
        view.onPageSwipe = onPageSwipe

        if coord.lastTemplate != backgroundTemplate ||
           coord.lastGrid != gridSpacing ||
           coord.lastLine != lineSpacing ||
           coord.lastBackground !== backgroundImage {
            view.configureBackground(template: backgroundTemplate, gridSpacing: gridSpacing,
                                     lineSpacing: lineSpacing, image: backgroundImage)
            coord.lastTemplate = backgroundTemplate
            coord.lastGrid = gridSpacing
            coord.lastLine = lineSpacing
            coord.lastBackground = backgroundImage
        }

        if coord.lastSystemMode != systemToolMode ||
           coord.lastPen != config ||
           coord.lastLasso != lassoActive {
            view.applyInteraction(pen: config, systemToolMode: systemToolMode, lassoActive: lassoActive)
            coord.lastSystemMode = systemToolMode
            coord.lastPen = config
            coord.lastLasso = lassoActive
        }

        if coord.lastResetToken != resetZoomToken {
            coord.lastResetToken = resetZoomToken
            view.fitToPage()
        }
    }

    static func dismantleUIView(_ view: PageViewportView, coordinator: Coordinator) {
        view.teardown()
    }
}
