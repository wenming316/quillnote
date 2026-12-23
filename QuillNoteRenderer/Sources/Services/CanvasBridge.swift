import Foundation
import SwiftUI
import PencilKit

/// 一页的完整内容快照：用于「固化」这类跨 store 操作的撤销/重做。
/// 与 PageSnapshot（跨页剪贴板）结构一致，但只作用于当前单页的恢复。
struct PageContentSnapshot {
    var page: Page
    var inkData: Data?
    var canvasData: Data?
    var inkSchemaData: Data?
    var texts: [TextAnnotation]
    var images: [(annotation: ImageAnnotation, data: Data?)]
}

/// 连接 SwiftUI 工具栏与 PencilKit 画布的桥。
/// 自定义工具栏下 PencilKit 不会把笔画注册进 undoManager，因此自维护 PKDrawing 快照栈。
/// 撤销/重做栈按 pageID 隔离：换页不串页，翻回来仍能撤销本页历史。
///
/// # v3.32（第五次重写撤销核心 —— 根治「撤销一次吃掉整批笔画」+「旧笔迹成批复活」+「重做永远失效」）
///
/// ## 取证结论（18.4s 录屏 10fps 逐帧像素级分析 + 连通域笔画计数 + 画布/缩略栏双曲线对照）
///
/// 1) **一次撤销吃掉整批笔画**：t=9.8 一次撤销删除的墨量 704px，精确等于 t=8.0~8.3
///    那批笔画的墨量 → 历史条目是按「delegate 回调批次」记的，不是按「笔画」记的。
///    PencilKit 对快速连写会合并回调，于是 N 笔只产生 1 条历史。
/// 2) **已撤销的旧笔迹成批复活**：t=10.8 用户刚落完一笔，t=9.7 那批刚被撤销掉的笔画
///    整批原地回到画布，且各连通域面积与原像素级完全一致（336 / 284 / 36 / 16），
///    说明**画布被换成了一张旧快照**，而不是重绘或磁盘回灌（磁盘/缩略栏此刻没有这批墨）。
/// 3) **重做永远失效**：全程 redo 按钮从未点亮 → redo 栈每次都被清空。
///
/// ## 真根因
///
/// `PKDrawing` 是**引用型**对象。`canvas.drawing` 与我们存进历史栈的 `PKDrawing`
/// 共享同一底层存储，而 PencilKit 会**原地**改写画布当前持有的那份 drawing。
/// 于是：
///   - 历史项 `.ink(h.last)` 存的是**活对象** → 随画布一起被改写 → 栈里躺着的
///     根本不是「那一时刻的快照」，而是「画布当前的样子」→ 撤销时把当前状态又写回去，
///     或者把某个被改写过的旧状态写回去 → **旧笔迹成批复活**；
///   - `h.redo.append(.ink(current))` 同样存活对象 → redo 快照随书写被改写 → redo 内容错乱；
///   - 程序化赋值（撤销/重做/清空）触发的 delegate 回声，用「字节相等」判定时
///     因 PencilKit 内部归一化而不等于基线 → 被误判成「用户新笔画」
///     → ①把刚应用的状态再压一条进 undo（栈被重复条目塞满），
///       ②执行 `redo.removeAll()` → **重做永远失效**。
///
/// ## 修复（不依赖回调时序、不依赖字节相等、不依赖对象引用语义）
///
/// 1) **历史项存不可变字节**：`HistoryItem.ink(Data)`，落盘/回放都用 `PKDrawing(data:)` 还原。
///    画布再怎么原地改写，都污染不到历史快照 —— 直接消灭「旧笔迹复活」的根本机制。
/// 2) **逐笔重建历史**：一次回调若带来 N 笔，就按「基线 + 前 k 笔」重建 N 条历史，
///    使**撤销一次恰好去掉一笔**（并用笔画前缀校验保证重建合法，不合法则退化为整批一条）。
/// 3) **三态回声判定**：程序化赋值时登记「期望状态 + 赋值前状态」，
///    回声按 (A)与基线等价 /(B)与期望状态等价 /(C)读到的仍是赋值前旧状态 三类分流；
///    A、B 只对齐基线（不入历史、不清 redo），C 直接忽略（画布尚未完成替换时的滞后读取）。
/// 4) **等价判定用几何而非字节**：笔画数相同 + 每笔渲染包围盒（2pt 容差）+ 墨水类型相同。
///    PencilKit 的内部归一化只改序列化字节、不改几何。
/// 5) **redo 只在真正的用户笔画时才清空**；redo/undo 快照同样是不可变字节。
///
/// 说明：固化（flatten）仍是双向历史项，可撤销/重做，逻辑保持不变。
final class CanvasBridge: ObservableObject {
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false

    /// 当前绑定的画布（弱引用）。
    private weak var canvas: PKCanvasView?
    private var currentPageID: UUID?

    /// 单条历史动作：笔迹快照，或固化双向转换（含固化前/后两个状态，双向可撤销重做）。
    ///
    /// v3.32：笔迹快照改为**不可变字节**（`PKDrawing.dataRepresentation()`）。
    /// 绝不能存 `PKDrawing` 对象本身 —— 那是引用型对象，会被 PencilKit 原地改写，
    /// 栈里的「快照」会随书写不断变化，撤销时就会把旧状态写回画布。
    enum HistoryItem {
        case ink(Data)
        case flatten(before: PageContentSnapshot, afterPage: Page)
    }

    /// 每页独立的历史栈。
    /// lastData 是该页「当前画布应有的状态」基线（不可变字节）。
    private struct History {
        var undo: [HistoryItem] = []
        var redo: [HistoryItem] = []
        var lastData: Data?
    }
    private var histories: [UUID: History] = [:]

    /// 程序化改动的回声登记：目标状态 + 赋值前的画布状态。
    private struct ProgrammaticEcho {
        /// 期望的画布状态（字节）。
        var target: Data
        /// 赋值前的画布状态（字节）；用于识别「画布尚未完成替换」时的滞后读取。
        var previous: Data?
    }
    /// 最近一次程序化改动的登记。
    /// 不在赋值后立即清除：PencilKit 的回声可能延迟到达，由下一次 handleDrawingChange 消费
    /// （若真实用户笔画先到，它必然既不等于 target 也不等于 previous，照常入栈）。
    private var pendingProgrammatic: ProgrammaticEcho?

    /// 外部程序化改动后的落盘回调（由画布 coordinator 注入）。
    var saveHook: ((PKDrawing) -> Void)?
    /// 整页内容快照的恢复回调（由 EditorView 注入）：撤销/重做固化时调用。
    /// 参数为目标快照；闭包内部负责恢复 page 元数据 + ink/text/image 三层 + 底图文件。
    var restorePageSnapshot: ((PageContentSnapshot) -> Void)?
    /// 固化状态切换中：旧画布即将因 sourceFile 变化被销毁，其 drawing（旧态）不得在
    /// dismantle 时落盘覆盖刚恢复的笔迹。dismantleUIView 检查此标志并消费后跳过保存。
    var discardCurrentCanvasSaveOnDismantle = false
    /// 请求丢弃当前画布的销毁保存（固化/撤销固化切换底图前调用）。
    func invalidateCurrentCanvasSave() { self.discardCurrentCanvasSaveOnDismantle = true }

    /// 当前画布的实时笔迹（套索/插入读取用）。
    var liveDrawing: PKDrawing { self.canvas?.drawing ?? PKDrawing() }

    /// 当前画布的设备显示尺寸（point，来自 GeometryReader，不被 zoom 污染）。
    /// 供图案/签名插入等需要在「设备坐标系」里定位的程序化改动使用，
    /// 避免误用逻辑画布尺寸（InkStore.canvasSize 现为设备无关的逻辑尺寸）。
    var currentDisplaySize: CGSize = .zero

    // MARK: - 历史容量

    /// 撤销栈最大条数（逐笔记之后，需要更多条数才能覆盖到足够的书写历史）。
    private static let maxUndoEntries = 200
    /// 撤销栈字节预算上限：超出后从最旧的一条开始丢弃，避免大页面把内存吃满。
    private static let maxUndoBytes = 64 * 1024 * 1024

    // MARK: - 等价判定（几何容差，不依赖字节）

    /// 两个 drawing 是否「视觉等价」。
    ///
    /// 不能只比字节：PencilKit 接收 drawing 后会做内部归一化，回读值与我们传入的
    /// 对象字节不同，但几何完全一致。若用字节相等做「是否变化」的判据，程序化改动
    /// 触发的 delegate 回声会被误判成用户笔画，进而污染撤销栈、清空 redo。
    ///
    /// 判据：笔画数相同，且每笔的渲染包围盒（2pt 容差）与墨水类型相同。
    /// 真实用户笔画必然使笔画数增加，因此不会被误判为等价。
    static func isEquivalent(_ a: PKDrawing, _ b: PKDrawing) -> Bool {
        if a.dataRepresentation() == b.dataRepresentation() { return true }
        let sa = a.strokes, sb = b.strokes
        guard sa.count == sb.count else { return false }
        for i in 0..<sa.count {
            let x = sa[i], y = sb[i]
            let bx = x.renderBounds, by = y.renderBounds
            if abs(bx.origin.x - by.origin.x) > 2 { return false }
            if abs(bx.origin.y - by.origin.y) > 2 { return false }
            if abs(bx.width - by.width) > 2 { return false }
            if abs(bx.height - by.height) > 2 { return false }
            if x.ink.inkType.rawValue != y.ink.inkType.rawValue { return false }
        }
        return true
    }

    /// 字节与 drawing 是否等价（字节相同，或几何等价）。
    private static func dataMatches(_ data: Data, _ drawing: PKDrawing) -> Bool {
        if data == drawing.dataRepresentation() { return true }
        // PKDrawing(data:) 是抛错初始化器（init(data:) throws），失败即字节非法。
        guard let restored = try? PKDrawing(data: data) else { return false }
        return self.isEquivalent(restored, drawing)
    }

    /// base 是否为 live 的笔画前缀（几何意义）。
    /// 只有前缀成立时，才能安全地按「基线 + 前 k 笔」重建逐笔历史。
    private static func isStrokePrefix(_ base: [PKStroke], _ live: [PKStroke]) -> Bool {
        guard base.count <= live.count else { return false }
        for i in 0..<base.count {
            let x = base[i], y = live[i]
            let bx = x.renderBounds, by = y.renderBounds
            if abs(bx.origin.x - by.origin.x) > 2 { return false }
            if abs(bx.origin.y - by.origin.y) > 2 { return false }
            if abs(bx.width - by.width) > 2 { return false }
            if abs(bx.height - by.height) > 2 { return false }
            if x.ink.inkType.rawValue != y.ink.inkType.rawValue { return false }
        }
        return true
    }

    // MARK: - 套索手势（连续预览，结束时形成一步可撤销操作）

    /// 套索连续拖拽开始：记录基线 drawing。
    private var gestureBase: PKDrawing?
    func beginGesture() { self.gestureBase = self.canvas?.drawing }

    /// 套索拖拽中的预览（不记历史，只同步基线 + 落盘）。
    func preview(_ drawing: PKDrawing) {
        guard let canvas = self.canvas else { return }
        self.applyProgrammatic(drawing, to: canvas)
    }

    /// 套索拖拽结束：把基线压入撤销栈，形成一步可撤销操作。
    func endGesture() {
        guard let base = self.gestureBase,
              let canvas = self.canvas,
              let id = self.currentPageID else { self.gestureBase = nil; return }
        // 只有确实发生了几何变化才形成一步历史，避免空操作污染撤销栈。
        if !Self.isEquivalent(base, canvas.drawing) {
            self.forcePushUndo(base.dataRepresentation(), pageID: id)
            self.setLast(canvas.drawing.dataRepresentation(), pageID: id)
        }
        self.gestureBase = nil
    }

    /// 一次性外部改动（删除/剪切/粘贴/插入图案签名）：记历史 + 落盘。
    func commitExternal(_ drawing: PKDrawing) {
        guard let canvas = self.canvas, let id = self.currentPageID else { return }
        self.forcePushUndo(canvas.drawing.dataRepresentation(), pageID: id)
        self.applyProgrammatic(drawing, to: canvas)
    }

    /// 固化：把固化转换（前/后两态）压入撤销栈，作为一步可撤销/重做的操作。
    /// before 为固化前完整快照；afterPage 为固化后的页元数据（底图已换成合成图）。
    func commitFlatten(before snapshot: PageContentSnapshot, afterPage: Page) {
        guard let id = self.currentPageID else { return }
        var h = history(for: id)
        h.undo.append(.flatten(before: snapshot, afterPage: afterPage))
        if h.undo.count > Self.maxUndoEntries { h.undo.removeFirst() }
        h.redo.removeAll()
        histories[id] = h
        self.publishState(for: id)
    }

    private func history(for id: UUID) -> History {
        if let h = histories[id] { return h }
        let h = History()
        histories[id] = h
        return h
    }

    /// 画布出现时绑定并建立该页基线（加载的笔迹作为起点，不进入撤销栈）。
    /// 翻回来仍保留该页既有 undo 历史。
    ///
    /// 基线取 **canvas.drawing 的真实回读值**，而不是外部传入的 drawing：
    /// PencilKit 接收后会内部归一化，只有回读值才与画布真实内容一致。
    /// 基线若用外部对象，后续「用户笔画 vs 基线」比较将永远不相等 → 误判 → 撤销栈污染。
    func attach(_ canvas: PKCanvasView, pageID: UUID) {
        self.canvas = canvas
        self.currentPageID = pageID
        var h = history(for: pageID)
        h.lastData = canvas.drawing.dataRepresentation()
        histories[pageID] = h
        self.publishState(for: pageID)
    }

    /// 画布 drawing 变化的统一入口（用户笔画，或程序化赋值的回声）。
    ///
    /// 四种情况分流：
    ///   A) 与**基线**等价 → 幂等（重复回调 / 已对齐）：只对齐基线，不入历史、不清 redo；
    ///   B) 与 **pendingProgrammatic.target** 等价 → 程序化回声：只对齐基线，不入历史、不清 redo；
    ///   C) 与 **pendingProgrammatic.previous** 等价 → 画布尚未完成替换时的滞后读取：
    ///      完全忽略这次回调（不入历史、不清 redo、不改基线）；
    ///   D) 其余 → 真实用户笔画：按笔画增量重建**逐笔**历史，清空 redo，基线前进。
    func handleDrawingChange() {
        guard let id = self.currentPageID, let canvas = self.canvas else { return }
        let live = canvas.drawing
        let liveData = live.dataRepresentation()
        var h = history(for: id)
        let baseData = h.lastData
        let baseDrawing = baseData.flatMap { try? PKDrawing(data: $0) }

        // A) 与基线等价 —— 幂等忽略（仅把基线对齐画布真实内容）。
        if let baseData, liveData == baseData {
            self.pendingProgrammatic = nil
            return
        }
        if let baseDrawing, Self.isEquivalent(live, baseDrawing) {
            self.pendingProgrammatic = nil
            h.lastData = liveData
            histories[id] = h
            return
        }

        if let pending = self.pendingProgrammatic {
            // B) 与程序化改动的期望状态等价 —— 这是「我自己的改动」的回声。
            // 绝不能入历史（否则撤销栈被重复条目塞满），也绝不能清空 redo。
            if let target = try? PKDrawing(data: pending.target), Self.isEquivalent(live, target) {
                self.pendingProgrammatic = nil
                h.lastData = liveData
                histories[id] = h
                return
            }
            // C) 读到的仍是赋值前的旧状态 —— 画布尚未完成本次替换（滞后读取）。
            // 忽略这次回调，等真正的回声/用户笔画到达再处理。
            if let previous = pending.previous,
               let prevDrawing = try? PKDrawing(data: previous),
               Self.isEquivalent(live, prevDrawing) {
                return
            }
        }

        // D) 真实用户笔画。
        self.pendingProgrammatic = nil
        let baseStrokes = baseDrawing?.strokes ?? []
        let liveStrokes = live.strokes
        var pushed = 0

        if liveStrokes.count > baseStrokes.count,
           Self.isStrokePrefix(baseStrokes, liveStrokes) {
            // 逐笔重建：一次回调带来 N 笔，就压 N 条历史，
            // 使「撤销一次恰好去掉一笔」，不再一次吃掉整批。
            let added = Array(liveStrokes[baseStrokes.count...])
            for k in 0..<added.count {
                var strokes = baseStrokes
                strokes.append(contentsOf: added[0..<k])
                h.undo.append(.ink(PKDrawing(strokes: strokes).dataRepresentation()))
                pushed += 1
            }
        } else if liveStrokes.count < baseStrokes.count, let baseData {
            // 笔画被删除（橡皮/套索删除）：整批记一步。
            h.undo.append(.ink(baseData))
            pushed = 1
        } else {
            // 笔画数不变但几何变了：多半是 PencilKit 在**笔画进行中**的中间回调。
            // 此时若入栈，历史里会留下「半截笔画」的快照，撤销时会出现残笔。
            // 因此只把基线推进到当前状态，不记历史；
            // 等这一笔真正完成（笔画数增加）时再补一条完整的撤销项。
            h.lastData = liveData
            histories[id] = h
            return
        }

        if pushed == 0 { return }
        self.trim(&h)
        h.redo.removeAll()
        h.lastData = liveData
        histories[id] = h
        self.publishState(for: id)
    }

    /// 丢弃过旧的撤销条目：条数超限或字节超预算时，从最旧的一条开始丢。
    private func trim(_ h: inout History) {
        while h.undo.count > Self.maxUndoEntries { h.undo.removeFirst() }
        var bytes = 0
        for item in h.undo {
            if case .ink(let data) = item { bytes += data.count }
        }
        while bytes > Self.maxUndoBytes, !h.undo.isEmpty {
            if case .ink(let data) = h.undo.removeFirst() { bytes -= data.count }
        }
    }

    /// 无条件把某 drawing 作为「上一步」压入该页撤销栈（主动操作使用）。
    private func forcePushUndo(_ data: Data, pageID: UUID) {
        var h = history(for: pageID)
        h.undo.append(.ink(data))
        self.trim(&h)
        h.redo.removeAll()
        histories[pageID] = h
        self.publishState(for: pageID)
    }

    /// 只同步某页基线（不记历史）。
    private func setLast(_ data: Data, pageID: UUID) {
        var h = history(for: pageID)
        h.lastData = data
        histories[pageID] = h
    }

    func undo() {
        guard let canvas = self.canvas, let id = self.currentPageID else { return }
        var h = history(for: id)
        guard let item = h.undo.popLast() else { return }
        // 当前状态取**画布实时内容**并立即冻结成不可变字节：
        // 绝不能把画布持有的活对象直接存进 redo —— 它会被 PencilKit 原地改写。
        let currentData = canvas.drawing.dataRepresentation()
        switch item {
        case .ink:
            h.redo.append(.ink(currentData))
        case .flatten:
            // 固化是可逆的双向项，原样压入 redo（redo 时施加 after 态）。
            h.redo.append(item)
        }
        histories[id] = h
        self.apply(item, to: canvas, pageID: id, direction: .undo)
    }

    func redo() {
        guard let canvas = self.canvas, let id = self.currentPageID else { return }
        var h = history(for: id)
        guard let item = h.redo.popLast() else { return }
        let currentData = canvas.drawing.dataRepresentation()
        switch item {
        case .ink:
            h.undo.append(.ink(currentData))
        case .flatten:
            h.undo.append(item)
        }
        histories[id] = h
        self.apply(item, to: canvas, pageID: id, direction: .redo)
    }

    /// 清屏：清空前的笔迹可撤销。
    func clear() {
        guard let canvas = self.canvas, let id = self.currentPageID else { return }
        self.forcePushUndo(canvas.drawing.dataRepresentation(), pageID: id)
        self.applyProgrammatic(PKDrawing(), to: canvas)
    }

    private enum ApplyDirection { case undo, redo }

    /// 应用一条历史动作：笔迹快照直接设 drawing；固化按其双向状态恢复对应一态。
    private func apply(_ item: HistoryItem, to canvas: PKCanvasView,
                       pageID: UUID, direction: ApplyDirection) {
        switch item {
        case .ink(let data):
            guard let drawing = try? PKDrawing(data: data) else { return }
            self.applyProgrammatic(drawing, to: canvas)
        case .flatten(let before, let afterPage):
            // 固化撤销 → 恢复固化前快照；重做 → 施加固化后状态（新底图 + 清空标注层）。
            // 切底图会触发画布重建；旧画布销毁时不得用其旧 drawing 覆盖刚恢复的数据。
            self.invalidateCurrentCanvasSave()
            if direction == .undo {
                self.restorePageSnapshot?(before)
            } else {
                self.restoreFlattenedState(afterPage: afterPage, pageID: pageID)
            }
            // 不再补写空 drawing：恢复闭包已按快照把笔迹文件写回（或删除）；
            // 在这里再 save 空笔迹会覆盖刚恢复的墨迹，导致「撤销固化后笔迹消失」。
        }
        self.publishState(for: pageID)
    }

    /// 重做固化：把页面切回固化后状态（底图=合成图、三层标注清空）。
    /// 画布因 sourceFile 变化重建，attach 会用恢复后的空笔迹重设基线，无需在此手动设置。
    private func restoreFlattenedState(afterPage: Page, pageID: UUID) {
        guard let restore = self.restorePageSnapshot else { return }
        let after = PageContentSnapshot(
            page: afterPage, inkData: nil, canvasData: nil, inkSchemaData: nil,
            texts: [], images: []
        )
        restore(after)
    }

    /// 程序化设置 drawing：**登记期望状态 → 对齐基线 → 赋值画布 → 回读确认 → 主动落盘**。
    ///
    /// 关键点：
    /// 1) 登记 `pendingProgrammatic`（目标 + 赋值前状态），使 delegate 回声能被三态判定
    ///    识别为「我自己的改动」：既不入历史、也不清空 redo；
    /// 2) 赋值前把基线对齐到目标：程序化赋值可能**同步**触发 delegate 回调，
    ///    此刻基线必须已等于目标，回声才能被幂等识别；
    /// 3) 赋值画布；
    /// 4) 回读确认：PencilKit 会内部归一化，回读值才是画布真实内容；
    ///    若回读到的仍是赋值前的旧状态（滞后），则基线与落盘都用目标态，
    ///    绝不能把旧状态写回磁盘 —— 那正是「旧笔迹成批复活」的来源之一；
    /// 5) 主动落盘（不依赖 delegate 是否回调），否则撤销后的状态可能只存在于内存、
    ///    换页/退出时又被旧数据覆盖。
    private func applyProgrammatic(_ drawing: PKDrawing, to canvas: PKCanvasView) {
        let previousData = canvas.drawing.dataRepresentation()
        let targetData = drawing.dataRepresentation()
        self.pendingProgrammatic = ProgrammaticEcho(target: targetData, previous: previousData)
        if let id = self.currentPageID { self.setLast(targetData, pageID: id) }
        canvas.drawing = drawing
        let actual = canvas.drawing
        let actualData = actual.dataRepresentation()
        if Self.dataMatches(actualData, drawing) {
            // 画布已确认应用目标：用回读值对齐基线并落盘。
            if let id = self.currentPageID { self.setLast(actualData, pageID: id) }
            self.saveHook?(actual)
        } else {
            // 回读仍是旧状态（画布尚未完成替换）：基线保持目标，落盘目标态（几何等价）。
            if let id = self.currentPageID { self.setLast(targetData, pageID: id) }
            self.saveHook?(drawing)
        }
    }

    /// 视图销毁时调用：只断开"当前正绑定"的那块画布。
    /// 关键：换页时 SwiftUI 可能先 attach 新画布再 dismantle 旧画布，
    /// 必须做身份校验，否则旧画布销毁会把新画布的引用清掉，导致撤销/重做/清空全部失效。
    /// 绝不修改 @Published —— 在 dismantleUIView（销毁过程中）发布会触发 AttributeGraph 崩溃。
    func detachQuietly(_ canvas: PKCanvasView) {
        guard self.canvas === canvas else { return }
        self.canvas = nil
        self.currentPageID = nil
        self.pendingProgrammatic = nil
    }

    /// 某页被删除或尺寸变化时丢弃其历史，避免撤销残留把旧笔迹重新写回。
    func forgetPage(_ pageID: UUID) {
        histories.removeValue(forKey: pageID)
        if self.currentPageID == pageID { self.publishState(for: pageID) }
    }

    /// 幂等发布：避免无变化也触发 SwiftUI 刷新。
    private func publishState(for id: UUID) {
        let h = history(for: id)
        let undo = !h.undo.isEmpty
        let redo = !h.redo.isEmpty
        if self.canUndo != undo || self.canRedo != redo {
            self.canUndo = undo
            self.canRedo = redo
        }
    }
}
