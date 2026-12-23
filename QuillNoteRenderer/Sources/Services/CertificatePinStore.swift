import Foundation
import Security
import CryptoKit

/// 按服务器地址（host:port）固定 HTTPS 证书的 SHA-256 指纹。
///
/// - 指纹是公钥证书的摘要，非机密，持久化在 UserDefaults（JSON）。
/// - TLS 握手时由 `PinningTrustDelegate` 读取本模块：若该地址已固定指纹，
///   则仅当服务端证书指纹命中时才放行，否则直接拒绝；未固定的地址沿用
///   “信任自签 HTTPS 证书”开关或系统默认校验。
/// - 换 NAS 地址不会串用旧地址的固定；同一地址可固定多个指纹（证书轮换）。
enum CertificatePinStore {
    /// 一条固定记录。key 形如 "nas.example.com:443"。
    struct CertPin: Codable, Hashable, Identifiable {
        var id: String { key + "|" + sha256 }
        let key: String
        let sha256: String       // 64 位小写十六进制
        let label: String
        let addedAt: Date
    }

    enum PinError: LocalizedError {
        case badURL
        case noCertificate

        var errorDescription: String? {
            switch self {
            case .badURL: return String(localized: "请填写有效的 https 服务器地址")
            case .noCertificate: return String(localized: "未读取到服务器证书，请检查地址与端口是否为 HTTPS WebDAV")
            }
        }
    }

    private static let defaultsKey = "nas.certificatePins"
    private static let rejectionLock = NSLock()
    private static var lastRejection: String?

    // MARK: - 地址规范化

    /// 把 host + port 归一化为比较键；HTTPS 缺省端口按 443。
    static func normalizedKey(host: String, port: Int?) -> String {
        let h = host.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(h):\(port ?? 443)"
    }

    /// 从 URL 取出 host:port 键；非 https 返回 nil。
    static func key(from url: URL) -> String? {
        guard url.scheme?.lowercased() == "https", let host = url.host else { return nil }
        return normalizedKey(host: host, port: url.port)
    }

    // MARK: - 存取

    static var all: [CertPin] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let list = try? JSONDecoder().decode([CertPin].self, from: data) else { return [] }
        return list
    }

    private static func save(_ list: [CertPin]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }

    /// 某地址已固定的全部指纹。
    static func pins(for key: String) -> [String] {
        all.filter { $0.key == key }.map { $0.sha256 }
    }

    static func isPinned(_ key: String) -> Bool { !pins(for: key).isEmpty }

    /// 新增一条固定（同地址同指纹不重复）。返回是否成功写入。
    @discardableResult
    static func add(key: String, sha256: String, label: String = "") -> Bool {
        let hex = normalize(sha256)
        guard hex.count == 64 else { return false }
        var list = all
        if !list.contains(where: { $0.key == key && $0.sha256 == hex }) {
            list.append(CertPin(key: key, sha256: hex, label: label, addedAt: Date()))
            save(list)
        }
        return true
    }

    /// 移除某地址的全部固定。
    static func remove(key: String) {
        save(all.filter { $0.key != key })
    }

    /// 仅移除某地址下的单条指纹。
    static func remove(key: String, sha256: String) {
        let hex = normalize(sha256)
        save(all.filter { !($0.key == key && $0.sha256 == hex) })
    }

    private static func normalize(_ value: String) -> String {
        value.lowercased().filter { $0.isHexDigit }
    }

    // MARK: - 指纹计算

    /// 取证书链叶证书的 DER SHA-256（小写十六进制）。
    static func fingerprint(of trust: SecTrust) -> String? {
        guard let cert = SecTrustGetCertificateAtIndex(trust, 0) else { return nil }
        let der = SecCertificateCopyData(cert) as Data
        let digest = SHA256.hash(data: der)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 展示用短指纹。
    static func short(_ sha256: String) -> String {
        sha256.count > 16 ? String(sha256.prefix(16)) + "…" : sha256
    }

    // MARK: - 拒绝标记
    // 把委托里的“取消挑战”映射为可读的中文错误（系统只会给出“已取消”）。

    static func markRejection(_ key: String) {
        rejectionLock.lock()
        lastRejection = key
        rejectionLock.unlock()
    }

    static func consumeRejection() -> String? {
        rejectionLock.lock()
        defer {
            lastRejection = nil
            rejectionLock.unlock()
        }
        return lastRejection
    }
}

// MARK: - 抓取当前服务器证书指纹（只观察，不建立信任）

extension CertificatePinStore {
    /// 对目标地址发一次探测请求，在 serverTrust 质询里读取叶证书指纹后立即取消握手。
    /// 不信任、不保存密码，仅用于“记录当前证书”。
    static func captureFingerprint(url: URL) async throws -> String {
        guard key(from: url) != nil else { throw PinError.badURL }
        let box = FingerprintBox()
        let session = URLSession(configuration: .ephemeral,
                                 delegate: CaptureTrustDelegate(box: box),
                                 delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.httpMethod = "PROPFIND"
        request.setValue("0", forHTTPHeaderField: "Depth")
        _ = try? await session.data(for: request)   // 挑战被取消，必然失败；指纹已在 box 中
        guard let value = box.value else { throw PinError.noCertificate }
        return value
    }
}

/// 线程安全的指纹容器。
private final class FingerprintBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?

    var value: String? {
        get {
            lock.lock(); defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock(); stored = newValue; lock.unlock()
        }
    }
}

/// 抓取用的会话委托：读到叶证书指纹即取消，绝不信任任何证书。
private final class CaptureTrustDelegate: NSObject, URLSessionDelegate {
    private let box: FingerprintBox

    init(box: FingerprintBox) { self.box = box }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            box.value = CertificatePinStore.fingerprint(of: trust)
        }
        completionHandler(.cancelAuthenticationChallenge, nil)
    }
}

/// WebDAV 会话的信任委托：按 host:port 执行证书指纹固定。
/// - 已固定地址：指纹命中才放行，否则拒绝并打上标记。
/// - 未固定地址：按 allowSelfSigned 放行自签，否则系统默认校验。
final class PinningTrustDelegate: NSObject, URLSessionDelegate {
    private let allowSelfSigned: Bool

    init(allowSelfSigned: Bool) { self.allowSelfSigned = allowSelfSigned }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        let key = CertificatePinStore.normalizedKey(host: challenge.protectionSpace.host,
                                                     port: challenge.protectionSpace.port)
        let pinned = CertificatePinStore.pins(for: key)
        if !pinned.isEmpty {
            if let fingerprint = CertificatePinStore.fingerprint(of: trust), pinned.contains(fingerprint) {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                CertificatePinStore.markRejection(key)
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
            return
        }

        if allowSelfSigned {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}
