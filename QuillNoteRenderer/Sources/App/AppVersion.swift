import Foundation

/// 版本号。
/// 递增规则（用户约定）：
/// - 小版本更新：+0.01  → 1.00 → 1.01
/// - 大版本更新：+0.10  → 1.01 → 1.10
/// - 重大更新：  +1.00  → 1.10 → 2.00
enum AppVersion {
    static let major = 2
    static let minor = 2

    static let number: String = String(format: "%d.%02d", major, minor)
    static let display: String = "v" + number
}

struct AppRelease: Identifiable {
    let version: String
    let highlights: [String]
    var id: String { version }
}

enum ReleaseHistory {
    static let items: [AppRelease] = [
        AppRelease(version: "2.02", highlights: [
            "修复大版面/超长表格文档只显示顶部一条、其余空白且无法书写：底图改为 CoreGraphics 按页面真实比例确定绘制（不再使用会被尺寸上限截断的 PDFKit thumbnail），并对超大底图做像素预算降采样",
            "底图按等比铺满绘制，页面逻辑画布与底图比例统一取自同一处（含 PDF 页面旋转与 EXIF 方向），极端长宽比不再回退成 A4 纸张",
            "页面/背景/画布几何每次布局自愈对齐到页面逻辑尺寸；翻页条并入底部布局，整页适配以真正可见的画布区域为基准"
        ]),
        AppRelease(version: "2.01", highlights: [
            "修复画布界面锁死：视口几何回调改为异步去重，不再在布局周期内同步写 SwiftUI 状态",
            "修复文档底图/纸型不显示：页面背景改为 Core Graphics 直接绘制，纸型线宽按缩放补偿，屏幕上恒定可见",
            "修复书写失效：画布保留系统滚动内部路径（禁用自身滚动/缩放），补齐缩放代理，系统笔模式提供有效默认工具",
            "缓存页面宽高比（不再每次刷新解析整本 PDF），书架长按菜单新增「导出 PDF」（位于「重命名」上方）"
        ]),
        AppRelease(version: "2.00", highlights: [
            "渲染层新架构（P3）：笔迹永远以页面点坐标原样保存（零改写、零衰减），整页通过等比 transform 呈现，跨设备笔迹相对粗细一致",
            "完整补齐原版全部功能：书架（文件夹 / 排序 / 视图 / 搜索 / 回收站 / 备份与恢复 / 版本历史）与编辑器（导入 PDF·DOCX·TXT·EPUB·图片、文字标注、图片标注与裁剪、图案与手写签名、套索、固化、模板与版式、书签、导出 PDF 等）",
            "撤销 / 重做复用已验证的撤销核心：历史存不可变字节、逐笔重建、三态回声判定与几何等价判定，逐笔撤销、重做可用、旧笔迹不复活",
            "页面缩略栏与缩略图缓存恢复：缩略图由统一合成管线生成（纸张 / 底图 / 文字 / 图片 / 笔迹），书写后去抖重建"
        ])
    ]
}
