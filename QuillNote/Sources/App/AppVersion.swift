import Foundation

/// 版本号。
/// 递增规则（用户约定）：
/// - 小版本更新：+0.01  → 1.00 → 1.01
/// - 大版本更新：+0.10  → 1.01 → 1.10
/// - 重大更新：  +1.00  → 1.10 → 2.00
enum AppVersion {
    /// 主版本。
    static let major = 3
    /// 次版本（百分位，00–99）。
    static let minor = 40

    /// 完整版本号，如 "1.00"。
    static let number: String = String(format: "%d.%02d", major, minor)
    /// 展示文本，如 "v1.00"。
    static let display: String = "v" + number
}

/// 一个历史版本的新增功能/变化说明。
struct AppRelease: Identifiable {
    let version: String
    let highlights: [String]
    var id: String { version }
}

/// 版本更新历史（从新到旧），供「版本历史」页展示。
/// 每条只列该版本新增的主要功能与关键变化。
enum ReleaseHistory {
    static let items: [AppRelease] = [
        AppRelease(version: "3.40", highlights: [
            "坐标架构主迁移（OwlLuna 式）：磁盘、画布、撤销栈、导出全程统一页面点坐标，永不因设备尺寸变化被改写",
            "设备适配与捏合全部由 zoomScale=base×user 承载，PencilKit 重光栅化保证线宽与底图等比，跨设备细笔不再消失、也不再越用越淡",
            "尺寸变化（旋转/分屏/缩略栏开关）只重排视口，不再保存或重建撤销栈，数据零回写、完全幂等"
        ]),
        AppRelease(version: "3.36", highlights: [
            "回退跨设备线宽缩放：笔迹粗细恢复到此前稳定的显示效果，不再随设备反复变淡",
            "修复细笔迹越用越看不见：保存与加载对称兜底最小可见线宽，不再逐次衰减",
            "已变细的旧笔迹自动抬回可见，缩略图与主画布同步恢复"
        ]),
        AppRelease(version: "3.35", highlights: [
            "修复小屏设备细笔迹消失：线宽同比缩放时兜住最小可见线宽，粗笔仍保持跨设备相对一致",
            "缩略图与主画布笔迹显示恢复一致，细笔迹不再只在缩略图可见",
            "保存方向线宽不缩放，保证逻辑坐标设备无关与跨设备往返幂等"
        ]),
        AppRelease(version: "3.34", highlights: [
            "跨设备笔迹粗细一致：线宽随设备坐标↔逻辑坐标变换同比缩放，同一文档在 iPad 与 iPhone 上显示粗细不再迥然不同",
            "笔迹标记固定时间戳：每笔落盘即刷新笔记本最后操作时间，备份/恢复据此判断新旧",
            "备份与恢复统一按时间戳（LWW）：本地更新才覆盖云端、云端更新才替换本地，多设备接力标记不再被旧备份冲掉"
        ]),
        AppRelease(version: "3.33", highlights: [
            "优化画笔模式切换：不论经典笔此前选的是手形还是其它画笔，切到系统笔后所有系统画笔都生效",
            "系统笔模式下手指可正常绘制（不再沿用经典笔手形的仅浏览行为），翻页改由双指滑动完成",
            "手形浏览态只保留在经典笔模式，模式切换互不影响各自画笔行为"
        ]),
        AppRelease(version: "3.32", highlights: [
            "根治「撤销一次吃掉整批笔画」：撤销历史按笔画逐条重建，一次撤销恰好去掉一笔",
            "根治「已撤销的旧笔迹成批复活」：撤销/重做快照改存不可变字节，不再被 PencilKit 原地改写",
            "根治「重做永远失效」：程序化回声按三态判定，不再误判为用户笔画而清空重做栈"
        ]),
        AppRelease(version: "3.30", highlights: [
            "根治「撤销后旧笔迹成批复活」：撤销栈快照一律取画布实时状态，程序化改动后同步基线并主动落盘，不再依赖 PencilKit 是否回调",
            "撤销到空后再次标记只出现新笔画，被撤销的旧笔迹不再复活；重做也写回正确状态",
            "连续撤销/重做任意多次均稳定；固化撤销/重做与缩略栏、导出版面行为保持不变"
        ]),
        AppRelease(version: "3.29", highlights: [
            "彻底修复撤销/重做错乱：废弃脆弱的数据指纹回调匹配，改为同步基线 + 幂等比对，程序化改动的异步回调不再污染撤销栈",
            "撤销到空后再次标记，之前撤销的笔迹不再成批重现；重做恢复正常工作",
            "连续撤销/重做任意多次均稳定；固化撤销/重做（v3.28 已支持）保持不变"
        ]),
        AppRelease(version: "3.28", highlights: [
            "修复撤销/重做错乱：程序化设置笔迹触发的回调改为数据指纹去重，不再污染撤销栈",
            "撤销后再次标记不再重现已撤销内容，重做恢复正常",
            "固化操作纳入撤销/重做：可撤销回固化前的笔迹/文字/图片与底图，也可重做"
        ]),
        AppRelease(version: "3.18", highlights: [
            "修复缩略栏开关/窗口尺寸变化时笔迹未重映射：有缩略栏、隐去缩略栏、导出 PDF 三者版面一致",
            "画布可用尺寸变化后先用旧尺寸落盘、再按新尺寸从逻辑坐标还原笔迹，杜绝坐标污染",
            "尺寸变化时清空该页旧坐标系撤销历史并重建基线，避免撤销把笔迹还原到错误位置"
        ]),
        AppRelease(version: "3.17", highlights: [
            "画布可见区域最大化：文档/图片页铺满可用区域，不再被版面 fit 矩形框住，消除右侧与底部死区",
            "放大后可自由平移浏览到文档边缘；笔迹锚定文档版面坐标，随视图移动而同步移动",
            "文字/浮动图片叠加层显式锚定文档版面，避免画布铺大后与导出错位"
        ]),
        AppRelease(version: "3.16", highlights: [
            "统一空白页版面：画布按笔记本纸张比例锚定，标记随版面等比缩放，有/无缩略栏时位置一致",
            "导出 PDF 按纸张比例铺满，去除横线底图两侧留白；横线密度与屏幕显示按同一基准对齐"
        ]),
        AppRelease(version: "3.15", highlights: [
            "打开文档/图片页时，画布可标记区域严格等于文档版面大小，版面以外的留白区域不再能标记或书写",
            "画布与底图、笔迹、文字、图片统一贴合到文档版面，已有笔迹位置与导出对齐不变；空白页仍使用整块画布"
        ]),
        AppRelease(version: "3.14", highlights: [
            "修复标记/书写时左侧缩略栏页面持续转圈的问题：笔迹变化不再删除缩略图缓存",
            "改为停笔后去抖并在后台静默重建、无缝替换，书写过程缩略栏不再重绘或转圈"
        ]),
        AppRelease(version: "3.13", highlights: [
            "新增「系统笔 / 经典笔」双模式：系统笔接入原生 PKToolPicker，得到 iPhone 自带标记同款工具条与原笔迹效果（水彩笔/钢笔/铅笔/荧光笔、原生压感）",
            "经典笔保留自研工具栏全部定制（手形浏览、粗细滑块、压感/笔锋档位）；模式可随时切换并记住选择，笔迹坐标与导出对齐不变"
        ]),
        AppRelease(version: "3.03", highlights: [
            "画笔粗细档位由 4 档扩展到 8 档（含 0.5 点极细笔到 32 点粗笔），页面放大后可选用更细的笔划",
            "新增粗细滑块 + 数值实时调节（0.5–64 点），放宽笔宽下限钳制，适应不同页面放大比例"
        ]),
        AppRelease(version: "3.02", highlights: [
            "整页缩放上限由 100 倍再提高到 150 倍，PDF 文档渲染档位上限由 4 档提高到 6 档（最高 8400px），高倍放大更清晰",
            "笔迹坐标、导出对齐与跨设备恢复逻辑不变"
        ]),
        AppRelease(version: "3.01", highlights: [
            "修复放大文档后底图变模糊：PDF 页按当前缩放档位动态提高渲染分辨率（最高 4 档=5600px），小字放大后更清晰",
            "后台分档渲染、保留旧图防闪白；图片页本为原图不受影响，笔迹坐标与导出对齐不变"
        ]),
        AppRelease(version: "3.00", highlights: [
            "文档页面放大倍率再次提升，整页缩放上限由 20 倍提高到 100 倍，表格小字等细节可看得更清楚",
            "缩放上限保持为可调常量，笔迹坐标、导出对齐与跨设备恢复逻辑不受影响"
        ]),
        AppRelease(version: "2.99", highlights: [
            "取消文档页面放大倍率过低限制，整页缩放上限由 4 倍提升到 20 倍，可更精细查看底图与笔迹",
            "缩放上限改为可调常量，笔迹坐标、导出对齐与跨设备恢复逻辑不受影响"
        ]),
        AppRelease(version: "2.98", highlights: [
            "修复自签证书 / 内网 IP / 非标端口 HTTPS 被 iOS ATS 在底层拦截导致 -1200 SSL 错误的问题",
            "Info.plist 增加 ATS 例外，Safari 可连通的 WebDAV 地址现在也可在 App 内连接"
        ]),
        AppRelease(version: "2.97", highlights: [
            "修复证书指纹固定地址连接失败时显示系统通用 SSL 错误的问题，改为明确的中文提示与解决步骤",
            "已固定指纹的地址出现 SSL/证书校验类错误（含 -1200）统一判定为证书不匹配并给出处理指引"
        ]),
        AppRelease(version: "2.96", highlights: [
            "NAS 备份新增「按服务器地址固定证书指纹」：每个地址(host:port)可记录服务器证书的 SHA-256 指纹",
            "固定后仅信任指纹匹配的证书，指纹不符即拒绝连接；换地址需重新固定，不受旧地址影响",
            "TLS 质询按地址校验证书链，未固定地址仍沿用自签开关/系统默认校验；不匹配给出明确中文提示"
        ]),
        AppRelease(version: "2.86", highlights: [
            "修复文档页面放大后左侧缩略栏无法滚动、无法点击定位的问题",
            "缩略栏始终保持在画布之上，背景层不再参与触摸命中，画布显式裁剪"
        ]),
        AppRelease(version: "2.85", highlights: [
            "缩略栏进入「选择页」后，可将所选页面按顺序导出为一个 PDF 文件",
            "点击界面上的版本号，可进入版本历史查看各版本新增功能与变化"
        ]),
        AppRelease(version: "2.75", highlights: [
            "备份改为逐字节内容比对（含笔迹），纯笔迹标记也会判定为新版本并覆盖同名备份",
            "备份后对账回收站：本地回收站为空时，删除云端所有已备份的回收站文档"
        ]),
        AppRelease(version: "2.65", highlights: [
            "废弃 v2.64 笔架系统，回退到 v2.54 稳定版",
            "备份文件名改为笔记标题原文（含中文），内容变化才覆盖云端同名文件"
        ]),
        AppRelease(version: "2.64", highlights: [
            "体验性移植笔架系统：多种原生笔型、笔架持久化与笔迹样本（已在 v2.65 废弃）"
        ]),
        AppRelease(version: "2.54", highlights: [
            "底部工具栏下移贴底、高度自适应，消除大片空白并扩大画布可用面积"
        ]),
        AppRelease(version: "2.53", highlights: [
            "顶部工具栏改回单行可横向滑动，窄屏也能访问全部工具",
            "新增「固化」按钮：把底图+笔迹+文字+图片合成位图替换原底图，标注与原文一体化"
        ]),
        AppRelease(version: "2.43", highlights: [
            "重构笔迹为设备无关逻辑坐标系，以底图 fit 矩形为锚，根治 iPad↔iPhone 恢复后笔迹放大错位"
        ]),
        AppRelease(version: "2.33", highlights: [
            "重写跨设备笔迹归一化，只用笔迹边界与画布尺寸判定，修复备份恢复后笔迹错位",
            "顶部工具条改双行完整显示"
        ]),
        AppRelease(version: "2.30", highlights: [
            "修复手形工具图标空白",
            "顶部工具栏改为横向可滚动，窄屏 iPhone 也能访问全部工具"
        ]),
        AppRelease(version: "2.20", highlights: [
            "缩略栏多选复制/删除，末尾新增/粘贴页",
            "插入图片改为缩小浮动对象，可点选裁剪、缩放、旋转、移动"
        ]),
        AppRelease(version: "2.14", highlights: [
            "新增手形工具：手指翻页/移动而不绘制，设为默认浏览态",
            "橡皮擦改为 bitmap 局部擦除"
        ]),
        AppRelease(version: "2.13", highlights: [
            "支持从其他 App 通过分享/打开方式导入羽笔记（文件类型声明 + 图片建本 + 自动打开）"
        ]),
        AppRelease(version: "2.12", highlights: [
            "重构 epub 解析（三级章节兜底），改用 WKWebView.pdf 官方 API 修复空白页"
        ]),
        AppRelease(version: "2.10", highlights: [
            "支持导入 epub：解包、WebKit 高保真渲染、分页合成 PDF，复用批注管线"
        ]),
        AppRelease(version: "2.02", highlights: [
            "整页缩放：背景/底图/文字层与笔迹同步缩放和平移，换页自动复位"
        ]),
        AppRelease(version: "2.00", highlights: [
            "双指缩放画布",
            "左侧可隐藏缩略栏",
            "页面书签收藏与快速跳转"
        ]),
        AppRelease(version: "1.93", highlights: [
            "我的签名支持导入图片预设",
            "修复导出 PDF 上下黑边"
        ]),
        AppRelease(version: "1.92", highlights: [
            "套索改为自然形状（手绘轮廓高亮并随变换同步）",
            "修复 PDF 上下黑边"
        ]),
        AppRelease(version: "1.91", highlights: [
            "修复自定义字体导入",
            "笔记本新增重命名"
        ]),
        AppRelease(version: "1.90", highlights: [
            "版式尺寸（A3/A4/A5/B5/Letter/Legal）与网格/横格间距可调",
            "毛笔画笔、文字输入工具（字号/字体/颜色 + 自定义字体导入），文字纳入 PDF 导出",
            "模板携带版式配置"
        ]),
        AppRelease(version: "1.80", highlights: [
            "笔记本模板体系：6 套内置模板 + 自定义模板增删改",
            "新建笔记本可选模板，书架卡片按模板真实渲染封面，编辑器可套用整套模板"
        ]),
        AppRelease(version: "1.74", highlights: [
            "调整插入图案/签名的默认位置与大小，以笔迹真实包围盒计算缩放"
        ]),
        AppRelease(version: "1.73", highlights: [
            "修复保存/打开我的签名闪退，签名缩略图改用 CoreGraphics 渲染并缓存"
        ]),
        AppRelease(version: "1.70", highlights: [
            "多页左右滑动翻页",
            "图案库（8 种预设）与手写签名库（保存/重命名/删除/插入）",
            "套索工具（框选/移动/缩放/删除/剪切/复制/粘贴/全选）"
        ]),
        AppRelease(version: "1.61", highlights: [
            "书架文件夹改版：文件夹卡片与笔记混排，点击进入子页面"
        ]),
        AppRelease(version: "1.60", highlights: [
            "书架新增文件夹（新建/重命名/删除/移动笔记本）",
            "视图模式（大中小图标+列表）与排序，均持久化"
        ]),
        AppRelease(version: "1.52", highlights: [
            "修复增量恢复无效，新增强制恢复全部入口"
        ]),
        AppRelease(version: "1.51", highlights: [
            "修复恢复导致笔记丢失：恢复前整库快照、失败回滚、一键回滚"
        ]),
        AppRelease(version: "1.50", highlights: [
            "备份文件名改纯 ASCII，规避中文路径编码问题",
            "改为增量备份恢复：每本独立文件，仅上传/恢复变化本"
        ]),
        AppRelease(version: "1.40", highlights: [
            "NAS 备份恢复（WebDAV，密码存 Keychain）",
            "整库单文件备份与合并式恢复"
        ]),
        AppRelease(version: "1.30", highlights: [
            "回收站：已删除笔记本列表、恢复/彻底删除/滑动删除/清空"
        ]),
        AppRelease(version: "1.20", highlights: [
            "批注叠加导出 PDF：白底+等比底图/纸型+笔迹 1:1 对齐",
            "记录每页画布尺寸，系统分享面板导出"
        ]),
        AppRelease(version: "1.12", highlights: [
            "文档导入改用原生文件选择器",
            "图片插入增加缩放/拖动/裁剪"
        ]),
        AppRelease(version: "1.10", highlights: [
            "导入 PDF/docx/txt 生成可批注文档页",
            "文档/图片页背景渲染与手写批注，相册/文件插入图片"
        ]),
        AppRelease(version: "1.03", highlights: [
            "修复翻页/加页后撤销重做清空失效，撤销栈按页隔离"
        ]),
        AppRelease(version: "1.02", highlights: [
            "修复删页无效、撤销重做无效、返回闪退"
        ]),
        AppRelease(version: "1.01", highlights: [
            "修复退出后笔记本丢失",
            "钢笔图标优化，修复加页后删页失效"
        ]),
        AppRelease(version: "1.00", highlights: [
            "PencilKit 手写批注核心：铅笔/钢笔/软笔/橡皮、颜色粗细、撤销重做、纸型背景、多页自动保存",
            "修复笔迹丢失，新增笔锋/压感设置、AppIcon 与版本号"
        ])
    ]
}
