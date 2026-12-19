import Foundation

/// 轻量、零依赖的 WebDAV 客户端：把整库备份文件上传到 NAS，以及列出 / 下载 / 删除备份。
/// 仅走 HTTPS；Basic 认证随请求构造；自签证书可按需放行（仅信任质询，不削弱其它安全策略）。
/// 从 OwlLuna 已验证实现移植到 QuillNote，错误文案改中文。
struct WebDAVClient: Sendable {
    let baseURL: URL               // 例如 https://nas.example.com/quillnote/backups/
    let username: String
    let password: String
    /// 自建 NAS 自签证书放行开关。默认 false 走系统校验；开启后对 serverTrust 质询放行。
    let allowSelfSigned: Bool

    /// 共享会话（各单例，避免反复创建导致 session 泄漏）。
    /// 委托按 host:port 执行“证书指纹固定”；未固定地址再按 allowSelfSigned 决定放行。
    private static let permissiveSession: URLSession = {
        let delegate = PinningTrustDelegate(allowSelfSigned: true)
        return URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
    }()
    private static let strictSession: URLSession = {
        let delegate = PinningTrustDelegate(allowSelfSigned: false)
        return URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
    }()

    private var session: URLSession {
        allowSelfSigned ? Self.permissiveSession : Self.strictSession
    }

    /// 统一包装请求：把底层 SSL / 取消质询错误映射为可读的中文提示。
    private func performData(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do { return try await session.data(for: request) }
        catch { throw Self.mapError(error, baseURL: baseURL) }
    }

    private func performUpload(_ request: URLRequest, from data: Data) async throws -> (Data, URLResponse) {
        do { return try await session.upload(for: request, from: data) }
        catch { throw Self.mapError(error, baseURL: baseURL) }
    }

    /// 错误映射：
    /// 1) 委托明确标记“指纹不匹配”（且地址匹配）→ 中文提示；
    /// 2) 兜底：该地址已固定指纹，却出现安全连接类错误（如系统 SSL 文案 -1200），
    ///    说明证书校验未通过，同样给中文提示，避免露出系统通用文案误导用户。
    private static func mapError(_ error: Error, baseURL: URL) -> Error {
        let key = CertificatePinStore.key(from: baseURL)
        if let rejected = CertificatePinStore.consumeRejection(), rejected == key {
            return WebDAVError.pinMismatch
        }
        if let key = key, CertificatePinStore.isPinned(key), isSecurityError(error) {
            return WebDAVError.pinMismatch
        }
        return error
    }

    /// NSURLError 里与安全连接 / 证书相关的错误码。
    private static func isSecurityError(_ error: Error) -> Bool {
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { return false }
        let securityCodes = [
            NSURLErrorSecureConnectionFailed,          // -1200，iOS 中文即“发生了 SSL 错误…”
            NSURLErrorServerCertificateHasBadDate,     // -1201
            NSURLErrorServerCertificateUntrusted,      // -1202
            NSURLErrorServerCertificateHasUnknownRoot, // -1203
            NSURLErrorServerCertificateNotYetValid,    // -1204
            NSURLErrorClientCertificateRejected,       // -1205
            NSURLErrorClientCertificateRequired,       // -1206
            NSURLErrorCancelled                        // -999，取消 serverTrust 质询
        ]
        return securityCodes.contains(ns.code)
    }

    enum WebDAVError: LocalizedError {
        case badURL
        case unauthorized
        case status(Int)
        case noData
        case invalidXML
        case pinMismatch

        var errorDescription: String? {
            switch self {
            case .badURL: return String(localized: "WebDAV 地址无效，需以 https:// 开头")
            case .unauthorized: return String(localized: "WebDAV 用户名或密码错误")
            case .status(let code): return String(format: String(localized: "WebDAV 请求失败（HTTP %d）"), code)
            case .noData: return String(localized: "服务器未返回数据")
            case .invalidXML: return String(localized: "无法解析服务器返回")
            case .pinMismatch: return String(localized: "证书校验未通过：该地址服务器的证书与已固定的指纹不一致，连接已阻止。若服务器证书已更换，请到「备份与恢复 → 证书指纹固定」删除该地址的旧指纹后重新固定；或移除该地址的证书固定后再连接。")
            }
        }
    }

    private func authenticatedRequest(_ url: URL, method: String, body: Data? = nil,
                                      extraHeaders: [String: String] = [:]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        var headers = extraHeaders
        if let auth = "\(username):\(password)".data(using: .utf8)?.base64EncodedString() {
            headers["Authorization"] = "Basic \(auth)"
        }
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        return request
    }

    /// 测试连接：发 PROPFIND，成功即视为可连通。
    func testConnection() async throws {
        let request = authenticatedRequest(baseURL, method: "PROPFIND",
                                           extraHeaders: ["Depth": "0", "Content-Type": "application/xml"])
        let (_, response) = try await performData(request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw WebDAVError.unauthorized }
        guard [200, 207].contains(code) else { throw WebDAVError.status(code) }
    }

    /// 确保远端目录存在（对完整路径发 MKCOL；201/405/207 均视为 OK）。
    func ensureDirectory() async throws {
        let request = authenticatedRequest(baseURL, method: "MKCOL")
        let (_, response) = try await performData(request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw WebDAVError.unauthorized }
        if ![201, 405, 207].contains(code) && code >= 400 { throw WebDAVError.status(code) }
    }

    /// 上传备份文件（PUT）。
    func upload(_ data: Data, to fileName: String) async throws {
        let target = baseURL.appendingPathComponent(fileName)
        let request = authenticatedRequest(target, method: "PUT", body: data,
                                           extraHeaders: ["Content-Type": "application/octet-stream"])
        let (_, response) = try await performUpload(request, from: data)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw WebDAVError.unauthorized }
        guard (200...299).contains(code) else { throw WebDAVError.status(code) }
    }

    /// 远端文件条目。
    struct RemoteFile: Sendable, Equatable {
        let name: String
        let size: Int64
        let modified: String?
    }

    /// PROPFIND 列出目录下的文件。
    func listFiles() async throws -> [RemoteFile] {
        let request = authenticatedRequest(baseURL, method: "PROPFIND",
                                           extraHeaders: ["Depth": "1", "Content-Type": "application/xml"])
        let (data, response) = try await performData(request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw WebDAVError.unauthorized }
        guard [200, 207].contains(code) else { throw WebDAVError.status(code) }
        return try parsePropfind(data)
    }

    /// 下载备份文件。
    func download(_ fileName: String) async throws -> Data {
        let target = baseURL.appendingPathComponent(fileName)
        let request = authenticatedRequest(target, method: "GET")
        let (data, response) = try await performData(request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw WebDAVError.unauthorized }
        guard (200...299).contains(code) else { throw WebDAVError.status(code) }
        return data
    }

    /// 删除远端文件。
    func delete(_ fileName: String) async throws {
        let target = baseURL.appendingPathComponent(fileName)
        let request = authenticatedRequest(target, method: "DELETE")
        let (_, response) = try await performData(request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw WebDAVError.unauthorized }
        guard (200...299).contains(code) else { throw WebDAVError.status(code) }
    }

    private func parsePropfind(_ data: Data) throws -> [RemoteFile] {
        guard !data.isEmpty else { throw WebDAVError.noData }
        let parser = PropfindParser()
        let xmlParser = XMLParser(data: data)
        xmlParser.delegate = parser
        guard xmlParser.parse() else { throw WebDAVError.invalidXML }
        return parser.files
    }
}

/// PROPFIND XML 解析器（Foundation XMLParser，零依赖）。
private final class PropfindParser: NSObject, XMLParserDelegate {
    private(set) var files: [WebDAVClient.RemoteFile] = []
    private var currentHref: String?
    private var currentSize: Int64 = 0
    private var currentModified: String?
    private var element = ""
    private var text = ""

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        element = qName ?? name
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
        let local = (qName ?? name).split(separator: ":").last.map(String.init) ?? name
        switch local {
        case "href":
            currentHref = text.trimmingCharacters(in: .whitespacesAndNewlines)
        case "getcontentlength":
            currentSize = Int64(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        case "getlastmodified":
            currentModified = text.trimmingCharacters(in: .whitespacesAndNewlines)
        case "response":
            if let href = currentHref, let decoded = href.removingPercentEncoding,
               !decoded.hasSuffix("/") {
                let fileName = (decoded as NSString).lastPathComponent
                if !fileName.isEmpty {
                    files.append(.init(name: fileName, size: currentSize, modified: currentModified))
                }
            }
            currentHref = nil; currentSize = 0; currentModified = nil
        default: break
        }
    }
}
