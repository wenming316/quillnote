import Foundation

/// 整库备份服务：把 QuillNote 目录（全部笔记本 / 笔迹 / 素材）打包成单个备份文件，
/// 经 WebDAV 上传；恢复时下载解包，按笔记本合并（不覆盖本地更新的版本），保留回收站状态。
/// 打包格式为自研轻量容器（纯 Foundation，零第三方依赖），比 AppleArchive 更易控、编译风险更低。
enum BackupService {
    static let fileExtension = "quillbackup"
    static let magic = "QNBK1"
    static let version: Int32 = 1

    enum BackupError: LocalizedError {
        case emptyLibrary
        case badBackup
        case newerVersion
        case packFailed(String)
        case unpackFailed(String)
        case restoreFailed(String)

        var errorDescription: String? {
            switch self {
            case .emptyLibrary: return String(localized: "没有可备份的笔记本")
            case .badBackup: return String(localized: "备份文件无效或已损坏")
            case .newerVersion: return String(localized: "备份来自更新版本的应用，请先升级应用")
            case .packFailed(let m): return String(format: String(localized: "打包失败：%@"), m)
            case .unpackFailed(let m): return String(format: String(localized: "解包失败：%@"), m)
            case .restoreFailed(let m): return String(format: String(localized: "恢复失败：%@"), m)
            }
        }
    }

    /// 恢复结果摘要。
    struct Summary: Sendable, Equatable {
        var added = 0       // 本地没有，新增
        var updated = 0     // 备份更新，覆盖
        var unchanged = 0   // 本地已是最新，跳过

        var message: String {
            var parts: [String] = []
            if added > 0 { parts.append(String(format: String(localized: "新增 %d 本"), added)) }
            if updated > 0 { parts.append(String(format: String(localized: "更新 %d 本"), updated)) }
            if unchanged > 0 { parts.append(String(format: String(localized: "跳过 %d 本（本地已是最新）"), unchanged)) }
            return parts.isEmpty ? String(localized: "备份中没有笔记本") : parts.joined(separator: "，")
        }
    }

    // MARK: - 打包

    /// 备份文件名：QuillNote备份 yyyy-MM-dd HHmm.quillbackup
    static func backupFileName(now: Date = Date()) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HHmm"
        fmt.locale = Locale(identifier: "zh_CN")
        return "QuillNote备份 \(fmt.string(from: now)).\(fileExtension)"
    }

    /// 把 root 目录下所有文件打成一个备份文件，返回临时文件 URL。
    static func createBackupFile(root: URL, now: Date = Date()) throws -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { throw BackupError.emptyLibrary }

        var entries: [(path: String, data: Data)] = []
        let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                       options: [.skipsHiddenFiles])
        while let item = enumerator?.nextObject() as? URL {
            let isFile = (try? item.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            guard isFile else { continue }
            let relative = item.path.replacingOccurrences(of: root.path + "/", with: "")
            guard let data = try? Data(contentsOf: item) else { continue }
            entries.append((relative, data))
        }
        guard !entries.isEmpty else { throw BackupError.emptyLibrary }

        var out = Data()
        out.append(contentsOf: Array(magic.utf8))
        appendInt32(version, to: &out)
        appendInt32(Int32(entries.count), to: &out)
        for entry in entries {
            let pathBytes = Array(entry.path.utf8)
            appendInt32(Int32(pathBytes.count), to: &out)
            out.append(contentsOf: pathBytes)
            appendInt64(Int64(entry.data.count), to: &out)
            out.append(entry.data)
        }

        let temp = fm.temporaryDirectory
            .appendingPathComponent("backup-\(UUID().uuidString).\(fileExtension)")
        do {
            try out.write(to: temp, options: .atomic)
        } catch {
            throw BackupError.packFailed(error.localizedDescription)
        }
        return temp
    }

    // MARK: - 解包

    /// 把备份文件解包到临时目录，返回目录 URL。
    static func extractBackup(_ fileURL: URL) throws -> URL {
        guard let data = try? Data(contentsOf: fileURL) else { throw BackupError.badBackup }
        do {
            let entries = try parseContainer(data)
            let fm = FileManager.default
            let dir = fm.temporaryDirectory.appendingPathComponent("restore-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for entry in entries {
                // 安全：拒绝绝对路径与 .. 穿越，防止恶意备份写到沙盒外。
                guard !entry.path.hasPrefix("/"),
                      !(entry.path as NSString).pathComponents.contains("..") else { continue }
                let target = dir.appendingPathComponent(entry.path)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try entry.data.write(to: target, options: .atomic)
            }
            return dir
        } catch let err as BackupError {
            throw err
        } catch {
            throw BackupError.unpackFailed(error.localizedDescription)
        }
    }

    private static func parseContainer(_ data: Data) throws -> [(path: String, data: Data)] {
        let magicLen = magic.utf8.count
        guard data.count >= magicLen + 8,
              String(data: data.prefix(magicLen), encoding: .utf8) == magic else {
            throw BackupError.badBackup
        }
        var cursor = magicLen
        let ver = readInt32(data, &cursor)
        guard ver == version else { throw BackupError.newerVersion }
        let count = Int(readInt32(data, &cursor))
        guard count >= 0 else { throw BackupError.badBackup }

        var result: [(String, Data)] = []
        result.reserveCapacity(count)
        for _ in 0..<count {
            let pathLen = Int(readInt32(data, &cursor))
            guard pathLen > 0, cursor + pathLen <= data.count else { throw BackupError.badBackup }
            guard let path = String(data: data.subdata(in: cursor..<(cursor + pathLen)), encoding: .utf8) else {
                throw BackupError.badBackup
            }
            cursor += pathLen
            let dataLen = Int(readInt64(data, &cursor))
            guard dataLen >= 0, cursor + dataLen <= data.count else { throw BackupError.badBackup }
            let payload = data.subdata(in: cursor..<(cursor + dataLen))
            cursor += dataLen
            result.append((path, payload))
        }
        return result
    }

    // MARK: - 合并恢复

    /// 把解包目录里的笔记本合并回真实 root。策略：
    /// - 本地没有该 id → 整目录复制进书架（含笔迹/素材/回收站状态）。
    /// - 本地有 → 比较 notebook.json 的 modifiedAt：备份更新则覆盖，否则保留本地。
    ///   删除走 update() 会更新 modifiedAt，故删除状态能被正确恢复、不会误判。
    /// - 调用方在完成后需 library.reloadFromDisk()。
    static func merge(from extractedDir: URL, into root: URL) throws -> Summary {
        let fm = FileManager.default
        let incomingNotebooks = extractedDir.appendingPathComponent("notebooks", isDirectory: true)
        guard fm.fileExists(atPath: incomingNotebooks.path) else { throw BackupError.badBackup }
        let localNotebooks = root.appendingPathComponent("notebooks", isDirectory: true)
        try fm.createDirectory(at: localNotebooks, withIntermediateDirectories: true)

        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        var summary = Summary()

        let incoming = (try? fm.contentsOfDirectory(at: incomingNotebooks, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for srcDir in incoming {
            let isDir = (try? srcDir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }
            let id = srcDir.lastPathComponent
            guard UUID(uuidString: id) != nil else { continue }
            let srcManifest = srcDir.appendingPathComponent("notebook.json")
            guard let srcData = try? Data(contentsOf: srcManifest),
                  let srcNote = try? decoder.decode(Notebook.self, from: srcData) else { continue }

            let dstDir = localNotebooks.appendingPathComponent(id, isDirectory: true)
            if !fm.fileExists(atPath: dstDir.path) {
                do {
                    try fm.moveItem(at: srcDir, to: dstDir)
                    summary.added += 1
                } catch {
                    throw BackupError.restoreFailed(error.localizedDescription)
                }
                continue
            }

            // 本地已有：比较时间决定保留谁。
            let dstManifest = dstDir.appendingPathComponent("notebook.json")
            let localNote = (try? Data(contentsOf: dstManifest)).flatMap { try? decoder.decode(Notebook.self, from: $0) }
            let localDate = localNote?.modifiedAt ?? Date.distantPast
            if srcNote.modifiedAt > localDate {
                // 备份更新：把 src 内容覆盖进去（先删本地目录，再移动）。
                do {
                    try fm.removeItem(at: dstDir)
                    try fm.moveItem(at: srcDir, to: dstDir)
                    summary.updated += 1
                } catch {
                    throw BackupError.restoreFailed(error.localizedDescription)
                }
            } else {
                summary.unchanged += 1
            }
            _ = encoder // 保持编译器不告警（编码器预留给未来写回场景）
        }
        return summary
    }

    /// 备份到 NAS：生成单文件 → 确保目录 → 上传。
    static func backup(client: WebDAVClient, root: URL, now: Date = Date()) async throws -> String {
        let file = try await Task.detached(priority: .userInitiated) {
            try createBackupFile(root: root, now: now)
        }.value
        defer { try? FileManager.default.removeItem(at: file) }
        let data = try Data(contentsOf: file)
        try await client.ensureDirectory()
        let name = backupFileName(now: now)
        try await client.upload(data, to: name)
        return name
    }

    /// 列出 NAS 上的备份文件（按名称倒序，最新在前）。
    static func remoteBackups(client: WebDAVClient) async throws -> [WebDAVClient.RemoteFile] {
        try await client.ensureDirectory()
        let all = try await client.listFiles()
        return all.filter { $0.name.hasSuffix(".\(fileExtension)") }
                  .sorted { $0.name > $1.name }
    }

    /// 从 NAS 下载一个备份并合并恢复。
    static func restore(client: WebDAVClient, file: WebDAVClient.RemoteFile, root: URL) async throws -> Summary {
        let data = try await client.download(file.name)
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("nas-restore-\(UUID().uuidString).\(fileExtension)")
        try data.write(to: temp)
        defer { try? FileManager.default.removeItem(at: temp) }
        let dir = try extractBackup(temp)
        defer { try? FileManager.default.removeItem(at: dir) }
        return try merge(from: dir, into: root)
    }

    // MARK: - 二进制读写小工具

    private static func appendInt32(_ value: Int32, to data: inout Data) {
        var v = value.littleEndian
        data.append(Data(bytes: &v, count: 4))
    }

    private static func appendInt64(_ value: Int64, to data: inout Data) {
        var v = value.littleEndian
        data.append(Data(bytes: &v, count: 8))
    }

    private static func readInt32(_ data: Data, _ cursor: inout Int) -> Int32 {
        let b0 = UInt32(data[cursor]); let b1 = UInt32(data[cursor + 1])
        let b2 = UInt32(data[cursor + 2]); let b3 = UInt32(data[cursor + 3])
        cursor += 4
        return Int32(bitPattern: b0 | (b1 << 8) | (b2 << 16) | (b3 << 24))
    }

    private static func readInt64(_ data: Data, _ cursor: inout Int) -> Int64 {
        var value: UInt64 = 0
        for i in 0..<8 { value |= UInt64(data[cursor + i]) << UInt64(8 * i) }
        cursor += 8
        return Int64(bitPattern: value)
    }
}

/// NAS 备份设置（密码存 Keychain，其余存 UserDefaults）。
struct NASBackupSettings: Sendable {
    var serverURL: String = ""
    var username: String = ""
    var allowSelfSigned: Bool = false

    func client(password: String) throws -> WebDAVClient {
        guard let url = URL(string: serverURL), url.scheme?.lowercased() == "https" else {
            throw WebDAVClient.WebDAVError.badURL
        }
        return WebDAVClient(baseURL: url, username: username, password: password,
                            allowSelfSigned: allowSelfSigned)
    }
}

/// 轻量 Keychain 封装（仅字符串，零依赖）。
enum KeychainStore {
    static func string(service: String, account: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else { return "" }
        return value
    }

    static func set(_ value: String, service: String, account: String) {
        let data = Data(value.utf8)
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        if SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecItemNotFound {
            var add = base
            add[kSecValueData as String] = data
            SecItemAdd(add as CFDictionary, nil)
        }
    }
}
