import Foundation

/// 版本号。
/// 递增规则（用户约定）：
/// - 小版本更新：+0.01  → 1.00 → 1.01
/// - 大版本更新：+0.10  → 1.01 → 1.10
/// - 重大更新：  +1.00  → 1.10 → 2.00
enum AppVersion {
    /// 主版本。
    static let major = 1
    /// 次版本（百分位，00–99）。
    static let minor = 71

    /// 完整版本号，如 "1.00"。
    static let number: String = String(format: "%d.%02d", major, minor)
    /// 展示文本，如 "v1.00"。
    static let display: String = "v" + number
}
