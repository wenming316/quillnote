import Foundation

/// 整库增量备份服务：每个笔记本独立打包成一个备份文件（纯 ASCII 文件名，规避 WebDAV 中文路径编码问题），
/// 备份时只上传「新增或自上次备份后有修改」的笔记本；恢复时只恢复「本地没有或云端更新」的笔记本。
/// 打包格式为自研轻量容器（纯 Foundation，零第三方依赖）。
enum BackupService {
    static let fileExtension = "qnbk"
    static let magic = "QNBK2"
    static let version: Int32 = 2

    enum BackupError: LocalizedError {
        case emptyLibrary
        case noRemoteBackup
        case badBackup
        case newerVersion
        case packFailed(String)
        case unpackFailed(String)
        case restoreFailed(String)

        var errorDescription: String? {
            switch self {
            case .emptyLibrary: return String(localized: "没有可备份的笔记本")
            case .noRemoteBackup: return String(localized: "NAS 上还没有备份")
            case .badBackup: return String(localized: "备份文件无效或已损坏")
            case .newerVersion: return String(localized: "备份来自更新版本的应用，请先升级应用")
            case .packFailed(let m): return String(format: String(localized: "打包失败：%@"), m)
            case .unpackFailed(let m): return String(format: String(localized: "解包失败：%@"), m)
            case .restoreFailed(let m): return String(format: String(localized: "恢复失败：%@"), m)
            }
        }
    }

    /// 一次备份/恢复的结果摘要。firstError 记录首个失败原因，便于用户反馈定位。
    struct Summary: Sendable, Equatable {
        var uploaded = 0     // 备份：本次上传
        var added = 0       // 恢复：本地没有，新增
        var updated = 0     // 恢复：云端更新，覆盖
        var skipped = 0     // 未变化，跳过（备份与恢复共用）
        var failed = 0
        var firstError: String?

        /// 备份结果文案。
        var backupMessage: String {
            var parts: [String] = []
            if uploaded > 0 { parts.append(String(format: String(localized: "上传 %d 本"), uploaded)) }
            if skipped > 0 { parts.append(String(format: String(localized: "未变化 %d 本"), skipped)) }
            if failed > 0 { parts.append(String(format: String(localized: "失败 %d 本"), failed)) }
            var base = parts.isEmpty ? String(localized: "没有需要备份的笔记本") : parts.joined(separator: "，")
            if let e = firstError { base += "\n" + String(format: String(localized: "首个错误：%@"), e) }
            return base
        }

        /// 恢复结果文案。
        var restoreMessage: String {
            var parts: [String] = []
            if added > 0 { parts.append(String(format: String(localized: "新增 %d 本"), added)) }
            if updated > 0 { parts.append(String(format: String(localized: "更新 %d 本"), updated)) }
            if skipped > 0 { parts.append(String(format: String(localized: "未变化 %d 本"), skipped)) }
            if failed > 0 { parts.append(String(format: String(localized: "失败 %d 本"), failed)) }
            var base = parts.isEmpty ? String(localized: "没有需要恢复的笔记本") : parts.joined(separator: "，")
            if let e = firstError { base += "\n" + String(format: String(localized: "首个错误：%@"), e) }
            return base
        }
    }

    /// 笔记本的备份标识：id + 修改时间（毫秒）+ 标题（用于文件名可读缩写）。
    struct NoteStamp: Sendable, Equatable {
        let id: UUID
        let modifiedMs: Int64
        var title: String = ""
    }

    // MARK: - 文件名（纯 ASCII）

    /// 由标题生成 ASCII 可读缩写：中文经 toLatin 转拼音后取各词首字母。
    /// 例如「我的笔记」→「wdbj」，「Meeting Notes」→「mn」。纯 ASCII 安全，规避 WebDAV 中文路径编码问题。
    static func slug(for title: String) -> String {
        let latin = title.applyingTransform(.toLatin, reverse: false) ?? title
        let words = latin.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let initials = words.compactMap { $0.first }.map { String($0) }.joined()
        let cleaned = initials.filter { $0.isLetter || $0.isNumber }
        return String(cleaned.prefix(12)).lowercased()
    }

    /// qn-<slug>-<uuid>-<毫秒时间戳>.qnbk —— 全 ASCII，slug 为标题缩写，便于辨认对应笔记。
    /// title 为空时退化为旧格式 qn-<uuid>-<ms>.qnbk。
    static func backupFileName(id: UUID, modifiedMs: Int64, title: String = "") -> String {
        let s = slug(for: title)
        if s.isEmpty {
            return "qn-\(id.uuidString)-\(modifiedMs).\(fileExtension)"
        }
        return "qn-\(s)-\(id.uuidString)-\(modifiedMs).\(fileExtension)"
    }

    /// 解析备份文件名，取出 id、修改时间戳（兼容有无 slug 的新旧格式）。
    static func parse(fileName: String) -> NoteStamp? {
        guard fileName.hasPrefix("qn-"), fileName.hasSuffix(".\(fileExtension)") else { return nil }
        let core = String(fileName.dropFirst(3).dropLast(fileExtension.count + 1))
        // 最后一段是毫秒时间戳。
        guard let lastDash = core.lastIndex(of: "-") else { return nil }
        let msStr = String(core[core.index(after: lastDash)...])
        guard let ms = Int64(msStr) else { return nil }
        let head = String(core[..<lastDash])
        // uuid 固定 36 字符，位于 head 末尾；其前的可选部分为 slug。
        guard head.count >= 36 else { return nil }
        let uuidStr = String(head.suffix(36))
        guard let id = UUID(uuidString: uuidStr) else { return nil }
        return NoteStamp(id: id, modifiedMs: ms)
    }

    private static func ms(_ date: Date) -> Int64 {
        Int64(date.timeIntervalSince1970 * 1000)
    }

    // MARK: - 读取本地笔记本

    /// 从磁盘读取所有笔记本的 id 与修改时间（不依赖内存状态，恢复后能立即反映落盘结果）。
    static func localNotes(in root: URL) -> [NoteStamp] {
        let fm = FileManager.default
        let dir = root.appendingPathComponent("notebooks", isDirectory: true)
        guard let subs = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return []
        }
        let decoder = JSONDecoder()
        var result: [NoteStamp] = []
        for sub in subs {
            let isDir = (try? sub.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir, let id = UUID(uuidString: sub.lastPathComponent) else { continue }
            let manifest = sub.appendingPathComponent("notebook.json")
            guard let data = try? Data(contentsOf: manifest),
                  let note = try? decoder.decode(Notebook.self, from: data) else { continue }
            result.append(NoteStamp(id: id, modifiedMs: ms(note.modifiedAt), title: note.title))
        }
        return result
    }

    /// 本地笔记本是否健康：主文件可解码且至少有一页。
    /// v1.50 事故可能留下「空壳」笔记本（有 notebook.json 但 pages 为空、时间较新），
    /// 这类本地数据应视为无效，允许被云端备份覆盖，否则增量恢复会误判为「本地已更新」而跳过。
    private static func localNotebookIsHealthy(_ id: UUID, root: URL) -> Bool {
        let manifest = root.appendingPathComponent("notebooks/\(id.uuidString)/notebook.json")
        guard let data = try? Data(contentsOf: manifest),
              let note = try? JSONDecoder().decode(Notebook.self, from: data) else { return false }
        return !note.pages.isEmpty
    }

    // MARK: - 单本打包 / 解包

    /// 把某本笔记本目录打包成容器数据（路径相对该笔记本目录）。
    private static func packNotebook(_ id: UUID, in root: URL) throws -> Data {
        let fm = FileManager.default
        let dir = root.appendingPathComponent("notebooks/\(id.uuidString)", isDirectory: true)
        guard fm.fileExists(atPath: dir.path) else { throw BackupError.emptyLibrary }

        // 用 subpaths(atPath:) 直接取相对路径，规避 enumerator 在 /var 与 /private/var
        // 标准化不一致时得到绝对路径、解包被跳过而产生「空包」的问题。
        var entries: [(path: String, data: Data)] = []
        guard let subpaths = fm.subpaths(atPath: dir.path) else {
            throw BackupError.packFailed(String(localized: "无法读取笔记本目录"))
        }
        for relative in subpaths {
            // 跳过隐藏文件/目录（如 .DS_Store、隔离区、快照）。
            if relative.components(separatedBy: "/").contains(where: { $0.hasPrefix(".") }) { continue }
            let full = dir.appendingPathComponent(relative)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: full.path, isDirectory: &isDir), !isDir.boolValue else { continue }
            guard let data = try? Data(contentsOf: full) else { continue }
            entries.append((relative, data))
        }
        // 关键：必须包含主文件，否则拒绝生成空包（空包一旦上云，恢复会清空本地）。
        guard entries.contains(where: { $0.path == "notebook.json" }) else {
            throw BackupError.packFailed(String(localized: "笔记本缺少主文件，已跳过备份"))
        }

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
        return out
    }

    /// 把容器数据解包到目标目录（该笔记本目录本身）。
    private static func unpackNotebook(_ data: Data, to dir: URL) throws {
        let entries = try parseContainer(data)
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for entry in entries {
            guard !entry.path.hasPrefix("/"),
                  !(entry.path as NSString).pathComponents.contains("..") else { continue }
            let target = dir.appendingPathComponent(entry.path)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try entry.data.write(to: target, options: .atomic)
        }
        // 解包后必须验证主文件存在且可解码，空包/坏包直接拒绝，绝不进入替换阶段。
        let manifest = dir.appendingPathComponent("notebook.json")
        guard let md = try? Data(contentsOf: manifest),
              let _ = try? JSONDecoder().decode(Notebook.self, from: md) else {
            throw BackupError.unpackFailed(String(localized: "备份内容不完整（缺少主文件）"))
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
            result.append((path, data.subdata(in: cursor..<(cursor + dataLen))))
            cursor += dataLen
        }
        return result
    }

    // MARK: - 增量备份

    /// 只上传「云端不存在同名文件」的笔记本（同名 = id 与修改时间未变 = 增量未变化）。
    static func incrementalBackup(client: WebDAVClient, root: URL) async throws -> Summary {
        let locals = localNotes(in: root)
        guard !locals.isEmpty else { throw BackupError.emptyLibrary }
        try await client.ensureDirectory()
        let remoteNames = Set((try await client.listFiles()).map { $0.name })

        var s = Summary()
        for note in locals {
            let name = backupFileName(id: note.id, modifiedMs: note.modifiedMs, title: note.title)
            if remoteNames.contains(name) {
                s.skipped += 1
                continue
            }
            do {
                let data = try packNotebook(note.id, in: root)
                try await client.upload(data, to: name)
                s.uploaded += 1
            } catch {
                s.failed += 1
                if s.firstError == nil { s.firstError = error.localizedDescription }
            }
        }
        return s
    }

    // MARK: - 恢复前本地快照与回滚（防误删双保险）

    /// 恢复开始前，把整个 notebooks 目录复制一份到本地隐藏快照，供一键回滚。
    /// 返回快照目录名；失败返回 nil（不阻断恢复，但会少一层保护）。
    @discardableResult
    static func snapshotBeforeRestore(root: URL) -> String? {
        let fm = FileManager.default
        let notebooks = root.appendingPathComponent("notebooks", isDirectory: true)
        guard fm.fileExists(atPath: notebooks.path) else { return nil }
        let name = "restore-snapshot-\(ms(Date()))"
        let snap = root.appendingPathComponent(".qn-\(name)", isDirectory: true)
        try? fm.removeItem(at: snap)
        do {
            try fm.copyItem(at: notebooks, to: snap)
            // 只保留最近 3 份，避免占用过多空间。
            let all = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
            let snaps = all.filter { $0.lastPathComponent.hasPrefix(".qn-restore-snapshot-") }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
            if snaps.count > 3 {
                for old in snaps.dropFirst(3) { try? fm.removeItem(at: old) }
            }
            return name
        } catch {
            return nil
        }
    }

    /// 列出本地可回滚的快照名（倒序，最新在前）。
    static func localSnapshots(root: URL) -> [String] {
        let fm = FileManager.default
        let all = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        return all.filter { $0.lastPathComponent.hasPrefix(".qn-restore-snapshot-") }
            .map { String($0.lastPathComponent.dropFirst(".qn-".count)) }
            .sorted { $0 > $1 }
    }

    /// 删除一个本地快照。
    static func deleteSnapshot(name: String, root: URL) {
        // 校验前缀，避免误删其它目录。
        guard name.hasPrefix("restore-snapshot-") else { return }
        let snap = root.appendingPathComponent(".qn-\(name)", isDirectory: true)
        try? FileManager.default.removeItem(at: snap)
    }

    /// 删除 NAS 上的一个备份文件。
    static func deleteRemoteBackup(file: WebDAVClient.RemoteFile, client: WebDAVClient) async throws {
        try await client.delete(file.name)
    }

    /// 把某个本地快照回滚为当前书架（安全替换：先隔离现状，失败可退回）。
    static func rollbackToSnapshot(name: String, root: URL) throws {
        let fm = FileManager.default
        let snap = root.appendingPathComponent(".qn-\(name)", isDirectory: true)
        guard fm.fileExists(atPath: snap.path) else { throw BackupError.badBackup }
        let notebooks = root.appendingPathComponent("notebooks", isDirectory: true)
        let work = root.appendingPathComponent(".qn-restore-work", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        let stamp = ms(Date())
        let isolated = work.appendingPathComponent("before-rollback-\(stamp)", isDirectory: true)

        var movedCurrent = false
        if fm.fileExists(atPath: notebooks.path) {
            try fm.moveItem(at: notebooks, to: isolated)
            movedCurrent = true
        }
        do {
            try fm.copyItem(at: snap, to: notebooks)
        } catch {
            if movedCurrent { try? fm.moveItem(at: isolated, to: notebooks) }
            throw BackupError.restoreFailed(error.localizedDescription)
        }
        if movedCurrent { try? fm.removeItem(at: isolated) }
    }

    // MARK: - 增量恢复

    /// 列出云端备份（过滤本格式，按文件名倒序）。
    static func remoteBackups(client: WebDAVClient) async throws -> [WebDAVClient.RemoteFile] {
        try await client.ensureDirectory()
        return (try await client.listFiles())
            .filter { parse(fileName: $0.name) != nil }
            .sorted { $0.name > $1.name }
    }

    /// 增量恢复：对每个 id 只取云端最新版本，且与本地比较——本地没有或云端更新才恢复。
    static func incrementalRestore(client: WebDAVClient, root: URL) async throws -> Summary {
        // 恢复前先本地整库快照，任何异常都能一键回滚。
        _ = snapshotBeforeRestore(root: root)
        try await client.ensureDirectory()
        let remote = try await client.listFiles()

        // 每个 id 只保留修改时间最大的那个备份文件。
        var latest: [UUID: (ms: Int64, file: WebDAVClient.RemoteFile)] = [:]
        for file in remote {
            guard let stamp = parse(fileName: file.name) else { continue }
            if let cur = latest[stamp.id], cur.ms >= stamp.modifiedMs { continue }
            latest[stamp.id] = (stamp.modifiedMs, file)
        }
        guard !latest.isEmpty else { throw BackupError.noRemoteBackup }

        let localMap = Dictionary(uniqueKeysWithValues: localNotes(in: root).map { ($0.id, $0) })
        var s = Summary()
        let fm = FileManager.default
        let notebooksDir = root.appendingPathComponent("notebooks", isDirectory: true)
        try fm.createDirectory(at: notebooksDir, withIntermediateDirectories: true)

        for (id, entry) in latest {
            let needRestore: Bool
            if let local = localMap[id] {
                // 云端更新，或本地是「空壳/损坏」（无有效页面）→ 都需要恢复。
                needRestore = entry.ms > local.modifiedMs || !localNotebookIsHealthy(id, root: root)
            } else {
                needRestore = true
            }
            if !needRestore {
                s.skipped += 1
                continue
            }
            do {
                try await restoreOne(id: id, file: entry.file, client: client, root: root)
                if localMap[id] == nil { s.added += 1 } else { s.updated += 1 }
            } catch {
                s.failed += 1
                if s.firstError == nil { s.firstError = error.localizedDescription }
            }
        }
        return s
    }

    /// 强制恢复：对云端每个 id 取最新版本，无条件用云端覆盖本地（不再按时间跳过）。
    /// 适用于本地残留空壳/损坏笔记本、增量恢复被误判跳过的场景。
    /// 安全性：恢复前自动整库快照；单本 restoreOne 仍是解包校验 + 隔离替换 + 失败回滚。
    static func forceRestore(client: WebDAVClient, root: URL) async throws -> Summary {
        _ = snapshotBeforeRestore(root: root)
        try await client.ensureDirectory()
        let remote = try await client.listFiles()

        var latest: [UUID: (ms: Int64, file: WebDAVClient.RemoteFile)] = [:]
        for file in remote {
            guard let stamp = parse(fileName: file.name) else { continue }
            if let cur = latest[stamp.id], cur.ms >= stamp.modifiedMs { continue }
            latest[stamp.id] = (stamp.modifiedMs, file)
        }
        guard !latest.isEmpty else { throw BackupError.noRemoteBackup }

        let localIDs = Set(localNotes(in: root).map { $0.id })
        var s = Summary()
        for (id, entry) in latest {
            do {
                try await restoreOne(id: id, file: entry.file, client: client, root: root)
                if localIDs.contains(id) { s.updated += 1 } else { s.added += 1 }
            } catch {
                s.failed += 1
                if s.firstError == nil { s.firstError = error.localizedDescription }
            }
        }
        return s
    }

    /// 恢复指定的单个备份文件（列表点某本时用）。
    /// 安全替换：先在临时区解包并校验，成功后再把旧目录隔离、新目录就位；
    /// 任何一步失败都把旧目录原样放回，绝不出现「删了本地又没写进去」的空窗。
    @discardableResult
    static func restoreOne(id: UUID, file: WebDAVClient.RemoteFile, client: WebDAVClient, root: URL) async throws -> Bool {
        let data = try await client.download(file.name)
        let fm = FileManager.default

        // 1) 下载 + 解包 + 校验，全在临时区完成；失败时本地笔记本目录纹丝不动。
        let tmp = fm.temporaryDirectory.appendingPathComponent("qnrestore-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        try unpackNotebook(data, to: tmp)

        // 2) 校验备份里的 id 与目标 id 一致，防止放错目录。
        let md = try Data(contentsOf: tmp.appendingPathComponent("notebook.json"))
        let restored = try JSONDecoder().decode(Notebook.self, from: md)
        guard restored.id == id else { throw BackupError.badBackup }

        // 3) 隔离区（在 notebooks 之外，不会被书架扫描误当作笔记本）。
        let work = root.appendingPathComponent(".qn-restore-work", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        let stamp = ms(Date())
        let incoming = work.appendingPathComponent("incoming-\(id.uuidString)-\(stamp)", isDirectory: true)
        let isolated = work.appendingPathComponent("isolated-\(id.uuidString)-\(stamp)", isDirectory: true)
        defer { try? fm.removeItem(at: incoming); try? fm.removeItem(at: isolated) }

        // 把校验通过的内容放进隔离区的 incoming。
        try fm.moveItem(at: tmp, to: incoming)

        let notebooks = root.appendingPathComponent("notebooks", isDirectory: true)
        try fm.createDirectory(at: notebooks, withIntermediateDirectories: true)
        let dst = notebooks.appendingPathComponent(id.uuidString, isDirectory: true)

        // 4) 旧目录先隔离（移动，不删除）。
        var movedOld = false
        if fm.fileExists(atPath: dst.path) {
            try fm.moveItem(at: dst, to: isolated)
            movedOld = true
        }
        // 5) 新目录就位；若失败，把旧目录原样放回。
        do {
            try fm.moveItem(at: incoming, to: dst)
        } catch {
            if movedOld { try? fm.moveItem(at: isolated, to: dst) }
            throw BackupError.restoreFailed(error.localizedDescription)
        }
        // 6) 成功后再删除隔离的旧目录。
        if movedOld { try? fm.removeItem(at: isolated) }
        return true
    }

    /// 从列表文件名恢复单本（解析 id 后调用 restoreOne）。
    @discardableResult
    static func restoreOne(file: WebDAVClient.RemoteFile, client: WebDAVClient, root: URL) async throws -> Bool {
        guard let stamp = parse(fileName: file.name) else { throw BackupError.badBackup }
        return try await restoreOne(id: stamp.id, file: file, client: client, root: root)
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
