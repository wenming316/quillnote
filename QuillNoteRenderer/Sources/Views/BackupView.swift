import SwiftUI

/// NAS 备份与恢复页：配置 WebDAV（HTTPS + Basic 认证 + 自签证书开关），
/// 测试连接、增量备份、增量恢复。密码存 Keychain，不落明文。
struct BackupView: View {
    @EnvironmentObject var library: LibraryStore

    @AppStorage("nas.serverURL") private var serverURL = ""
    @AppStorage("nas.username") private var username = ""
    @AppStorage("nas.allowSelfSigned") private var allowSelfSigned = false

    @State private var password = ""
    @State private var remoteFiles: [WebDAVClient.RemoteFile] = []
    @State private var busy = false
    @State private var busyText = ""
    @State private var message: String?
    @State private var confirmingRestore: WebDAVClient.RemoteFile?
    @State private var confirmingIncrementalRestore = false
    @State private var confirmingForceRestore = false
    @State private var didLoadPassword = false
    @State private var localSnapshots: [String] = []
    @State private var confirmingRollback: String?
    @State private var confirmingDeleteBackup: WebDAVClient.RemoteFile?
    @State private var confirmingDeleteSnapshot: String?
    @State private var pinRecords: [CertificatePinStore.CertPin] = []

    private let keychainService = "QuillNote.NASBackup"

    /// 当前填写地址归一化后的 host:port 键。
    private var currentPinKey: String? {
        guard let url = URL(string: serverURL) else { return nil }
        return CertificatePinStore.key(from: url)
    }

    var body: some View {
        Form {
            serverSection
            pinSection
            connectionSection
            backupSection
            if !remoteFiles.isEmpty { remoteSection }
            if !localSnapshots.isEmpty { rollbackSection }
        }
        .navigationTitle(String(localized: "备份与恢复"))
        .navigationBarTitleDisplayMode(.inline)
        .overlay { busyOverlay }
        .alert(String(localized: "提示"), isPresented: .init(
            get: { message != nil },
            set: { if !$0 { message = nil } }
        )) {
            Button(String(localized: "好"), role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
        .alert(String(localized: "从 NAS 恢复"), isPresented: .init(
            get: { confirmingRestore != nil },
            set: { if !$0 { confirmingRestore = nil } }
        )) {
            Button(String(localized: "取消"), role: .cancel) { confirmingRestore = nil }
            Button(String(localized: "恢复"), role: .destructive) {
                if let file = confirmingRestore { restoreAndReport(file) }
                confirmingRestore = nil
            }
        } message: {
            Text(String(localized: "恢复会把备份中的笔记本加入书架：本地没有的会新增，备份更新的会覆盖，本地更新的会保留。继续？"))
        }
        .alert(String(localized: "增量恢复"), isPresented: $confirmingIncrementalRestore) {
            Button(String(localized: "取消"), role: .cancel) {}
            Button(String(localized: "恢复"), role: .destructive) { incrementalRestoreAndReport() }
        } message: {
            Text(String(localized: "仅恢复本地没有或云端较新的笔记本，不覆盖本地更新的内容。恢复前会自动做本地快照。继续？"))
        }
        .alert(String(localized: "强制恢复全部"), isPresented: $confirmingForceRestore) {
            Button(String(localized: "取消"), role: .cancel) {}
            Button(String(localized: "强制恢复"), role: .destructive) { forceRestoreAndReport() }
        } message: {
            Text(String(localized: "用云端最新的每本笔记覆盖本地全部笔记本（含本地较新的）。恢复前会自动做本地快照，可在下方回滚。继续？"))
        }
        .alert(String(localized: "回滚到本地快照"), isPresented: .init(
            get: { confirmingRollback != nil },
            set: { if !$0 { confirmingRollback = nil } }
        )) {
            Button(String(localized: "取消"), role: .cancel) { confirmingRollback = nil }
            Button(String(localized: "回滚"), role: .destructive) {
                if let name = confirmingRollback { rollbackAndReport(name) }
                confirmingRollback = nil
            }
        } message: {
            Text(String(localized: "将用恢复前的本地快照替换当前书架，当前内容会先被隔离保存。继续？"))
        }
        .alert(String(localized: "删除云端备份"), isPresented: .init(
            get: { confirmingDeleteBackup != nil },
            set: { if !$0 { confirmingDeleteBackup = nil } }
        )) {
            Button(String(localized: "取消"), role: .cancel) { confirmingDeleteBackup = nil }
            Button(String(localized: "删除"), role: .destructive) {
                if let file = confirmingDeleteBackup { deleteBackupAndReport(file) }
                confirmingDeleteBackup = nil
            }
        } message: {
            Text(String(localized: "删除后该备份将无法恢复，确定删除所选云端备份？"))
        }
        .alert(String(localized: "删除本地快照"), isPresented: .init(
            get: { confirmingDeleteSnapshot != nil },
            set: { if !$0 { confirmingDeleteSnapshot = nil } }
        )) {
            Button(String(localized: "取消"), role: .cancel) { confirmingDeleteSnapshot = nil }
            Button(String(localized: "删除"), role: .destructive) {
                if let name = confirmingDeleteSnapshot { deleteSnapshotAndReport(name) }
                confirmingDeleteSnapshot = nil
            }
        } message: {
            Text(String(localized: "删除后无法再回滚到该快照，确定删除？"))
        }
        .onAppear { loadPassword(); reloadSnapshots(); reloadPins() }
        .disabled(busy)
    }

    // MARK: - 分段视图（拆分以减轻 SwiftUI 类型检查负担）

    @ViewBuilder
    private var serverSection: some View {
        Section(String(localized: "服务器设置")) {
            LabeledContent(String(localized: "地址")) {
                TextField("https://nas.example.com/quillnote/backups/", text: $serverURL)
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    .multilineTextAlignment(.trailing)
                    .font(.subheadline)
            }
            LabeledContent(String(localized: "用户名")) {
                TextField(String(localized: "用户名"), text: $username)
                    .textContentType(.username)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    .multilineTextAlignment(.trailing)
                    .font(.subheadline)
            }
            LabeledContent(String(localized: "密码")) {
                SecureField(String(localized: "密码"), text: $password)
                    .textContentType(.password)
                    .multilineTextAlignment(.trailing)
                    .font(.subheadline)
            }
            Toggle(String(localized: "信任自签 HTTPS 证书"), isOn: $allowSelfSigned)
        }
    }

    @ViewBuilder
    private var pinSection: some View {
        Section {
            if let key = currentPinKey {
                let pinned = CertificatePinStore.pins(for: key)
                if pinned.isEmpty {
                    Text(String(format: String(localized: "当前地址 %@ 尚未固定证书指纹"), key))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Label {
                        Text(String(format: String(localized: "已固定 %d 个证书指纹"), pinned.count))
                    } icon: {
                        Image(systemName: "checkmark.shield.fill").foregroundStyle(.green)
                    }
                    .font(.subheadline)
                    ForEach(pinned, id: \.self) { fp in
                        HStack {
                            Text(fp).font(.caption2).monospaced().lineLimit(1)
                            Spacer()
                            Button(role: .destructive) { removePin(key: key, sha256: fp) } label: {
                                Image(systemName: "trash").font(.caption)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }

                Button {
                    captureAndPin(key: key)
                } label: {
                    Label(String(localized: "固定当前服务器证书指纹"), systemImage: "lock.badge.plus")
                }
            } else {
                Text(String(localized: "请填写有效的 https 地址后可固定证书指纹"))
                    .font(.caption).foregroundStyle(.secondary)
            }

            if !pinRecords.isEmpty {
                NavigationLink {
                    PinRecordsView(records: pinRecords) { key, fp in
                        self.removePin(key: key, sha256: fp)
                        self.pinRecords = CertificatePinStore.all
                    }
                } label: {
                    Label(String(format: String(localized: "管理已固定地址（%d）"), pinRecords.count),
                          systemImage: "list.bullet.rectangle")
                }
            }
        } header: {
            Text(String(localized: "证书指纹固定（按地址）"))
        } footer: {
            Text(String(localized: "固定后该地址只信任指纹匹配的证书，指纹不匹配会拒绝连接；更换服务器地址需重新固定。未固定的地址仍按上方“信任自签 HTTPS 证书”开关或系统默认校验处理。"))
        }
    }

    @ViewBuilder
    private var connectionSection: some View {
        Section {
            Button {
                run(String(localized: "正在连接…")) { client in
                    try await client.testConnection()
                    self.message = String(localized: "连接成功")
                }
            } label: {
                Label(String(localized: "测试连接"), systemImage: "network")
            }
        } header: {
            Text(String(localized: "连接"))
        } footer: {
            Text(String(localized: "仅支持 HTTPS WebDAV（群晖、威联通等 NAS）。使用自签证书请开启上方开关。"))
        }
    }

    @ViewBuilder
    private var backupSection: some View {
        Section {
            Button {
                let root = library.storageRoot
                run(String(localized: "正在备份…")) { client in
                    let summary = try await BackupService.incrementalBackup(client: client, root: root)
                    self.message = String(format: String(localized: "备份完成：%@"), summary.backupMessage)
                }
            } label: {
                Label(String(localized: "增量备份到 NAS"), systemImage: "externaldrive.badge.icloud")
            }
            Button {
                confirmingIncrementalRestore = true
            } label: {
                Label(String(localized: "从 NAS 增量恢复"), systemImage: "arrow.triangle.2.circlepath")
            }
            Button {
                confirmingForceRestore = true
            } label: {
                Label(String(localized: "从 NAS 强制恢复全部"), systemImage: "arrow.down.to.line")
            }
            Button {
                run(String(localized: "正在获取备份列表…")) { client in
                    self.remoteFiles = try await BackupService.remoteBackups(client: client)
                    if self.remoteFiles.isEmpty {
                        self.message = String(localized: "NAS 上还没有备份")
                    }
                }
            } label: {
                Label(String(localized: "列出 NAS 上的备份"), systemImage: "list.bullet")
            }
        } header: {
            Text(String(localized: "增量备份与恢复"))
        } footer: {
            Text(String(localized: "备份以笔记标题命名（含中文）：文字、笔迹标记、图片等任何变化都会覆盖云端同名文件，无变化则跳过；本地回收站为空时会清理云端已备份的回收站文档。恢复仅更新本地没有或云端较新的笔记本。"))
        }
    }

    @ViewBuilder
    private var remoteSection: some View {
        Section {
            ForEach(remoteFiles, id: \.name) { file in
                Button {
                    confirmingRestore = file
                } label: {
                    HStack {
                        Label(file.name, systemImage: "arrow.counterclockwise")
                        Spacer()
                        Text(formatSize(file.size))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        confirmingDeleteBackup = file
                    } label: {
                        Label(String(localized: "删除"), systemImage: "trash")
                    }
                }
            }
        } header: {
            Text(String(localized: "云端备份"))
        } footer: {
            Text(String(localized: "点按恢复；向左滑动可删除备份。"))
        }
    }

    @ViewBuilder
    private var rollbackSection: some View {
        Section {
            ForEach(localSnapshots, id: \.self) { name in
                Button {
                    confirmingRollback = name
                } label: {
                    Label(name, systemImage: "clock.arrow.circlepath")
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        confirmingDeleteSnapshot = name
                    } label: {
                        Label(String(localized: "删除"), systemImage: "trash")
                    }
                }
            }
        } header: {
            Text(String(localized: "恢复前本地快照"))
        } footer: {
            Text(String(localized: "每次恢复前会自动保存一份当前书架。若恢复后笔记异常，可点快照回滚；向左滑动可删除快照。"))
        }
    }

    @ViewBuilder
    private var busyOverlay: some View {
        if busy {
            ZStack {
                Color.black.opacity(0.25).ignoresSafeArea()
                VStack(spacing: 14) {
                    ProgressView()
                    Text(busyText).font(.subheadline)
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    // MARK: - 逻辑

    /// 构造客户端并运行异步任务，统一处理忙碌态与错误提示。
    private func run(_ text: String, _ work: @escaping (WebDAVClient) async throws -> Void) {
        savePassword()
        guard let client = try? makeClient() else {
            message = String(localized: "请填写有效的 https 服务器地址")
            return
        }
        busy = true
        busyText = text
        Task {
            defer { busy = false }
            do { try await work(client) }
            catch { message = error.localizedDescription }
        }
    }

    /// 单本恢复（列表点某本）。
    private func restoreAndReport(_ file: WebDAVClient.RemoteFile) {
        savePassword()
        guard let client = try? makeClient() else {
            message = String(localized: "请填写有效的 https 服务器地址")
            return
        }
        let root = library.storageRoot
        busy = true
        busyText = String(localized: "正在恢复…")
        Task {
            defer { busy = false }
            do {
                _ = BackupService.snapshotBeforeRestore(root: root)
                try await BackupService.restoreOne(file: file, client: client, root: root)
                await MainActor.run {
                    self.library.reloadFromDisk()
                    self.reloadSnapshots()
                }
                self.message = String(localized: "已恢复所选笔记本")
            } catch {
                self.message = error.localizedDescription
            }
        }
    }

    /// 增量恢复全部：只恢复本地没有或云端较新的笔记本。
    private func incrementalRestoreAndReport() {
        savePassword()
        guard let client = try? makeClient() else {
            message = String(localized: "请填写有效的 https 服务器地址")
            return
        }
        let root = library.storageRoot
        busy = true
        busyText = String(localized: "正在恢复…")
        Task {
            defer { busy = false }
            do {
                let summary = try await BackupService.incrementalRestore(client: client, root: root)
                await MainActor.run {
                    self.library.reloadFromDisk()
                    self.reloadSnapshots()
                }
                self.message = String(format: String(localized: "恢复完成：%@"), summary.restoreMessage)
            } catch {
                self.message = error.localizedDescription
            }
        }
    }

    /// 强制恢复全部：无条件用云端每本最新版本覆盖本地。
    private func forceRestoreAndReport() {
        savePassword()
        guard let client = try? makeClient() else {
            message = String(localized: "请填写有效的 https 服务器地址")
            return
        }
        let root = library.storageRoot
        busy = true
        busyText = String(localized: "正在强制恢复…")
        Task {
            defer { busy = false }
            do {
                let summary = try await BackupService.forceRestore(client: client, root: root)
                await MainActor.run {
                    self.library.reloadFromDisk()
                    self.reloadSnapshots()
                }
                self.message = String(format: String(localized: "恢复完成：%@"), summary.restoreMessage)
            } catch {
                self.message = error.localizedDescription
            }
        }
    }

    /// 重新读取本地快照列表。
    private func reloadSnapshots() {
        localSnapshots = BackupService.localSnapshots(root: library.storageRoot)
    }

    /// 重新读取已固定的证书指纹记录。
    private func reloadPins() {
        pinRecords = CertificatePinStore.all
    }

    /// 抓取当前服务器证书并把指纹固定到该地址。抓取时临时放行 serverTrust 以读取证书，
    /// 但只取指纹、绝不建立信任，也不发送密码。
    private func captureAndPin(key: String) {
        guard let url = URL(string: serverURL), CertificatePinStore.key(from: url) != nil else {
            message = String(localized: "请填写有效的 https 服务器地址")
            return
        }
        savePassword()
        busy = true
        busyText = String(localized: "正在读取服务器证书…")
        Task {
            defer { busy = false }
            do {
                let fp = try await CertificatePinStore.captureFingerprint(url: url)
                CertificatePinStore.add(key: key, sha256: fp, label: serverURL)
                await MainActor.run {
                    self.reloadPins()
                    self.message = String(format: String(localized: "已固定证书指纹：%@"), CertificatePinStore.short(fp))
                }
            } catch {
                self.message = error.localizedDescription
            }
        }
    }

    /// 移除某地址的一条证书指纹。
    private func removePin(key: String, sha256: String) {
        CertificatePinStore.remove(key: key, sha256: sha256)
        if CertificatePinStore.pins(for: key).isEmpty {
            CertificatePinStore.remove(key: key)
        }
        reloadPins()
        message = String(localized: "已移除该证书指纹")
    }

    /// 删除一个云端备份。
    private func deleteBackupAndReport(_ file: WebDAVClient.RemoteFile) {
        savePassword()
        guard let client = try? makeClient() else {
            message = String(localized: "请填写有效的 https 服务器地址")
            return
        }
        busy = true
        busyText = String(localized: "正在删除备份…")
        Task {
            defer { busy = false }
            do {
                try await BackupService.deleteRemoteBackup(file: file, client: client)
                let fresh = try await BackupService.remoteBackups(client: client)
                await MainActor.run { self.remoteFiles = fresh }
                self.message = String(localized: "已删除云端备份")
            } catch {
                self.message = error.localizedDescription
            }
        }
    }

    /// 删除一个本地快照。
    private func deleteSnapshotAndReport(_ name: String) {
        BackupService.deleteSnapshot(name: name, root: library.storageRoot)
        reloadSnapshots()
        message = String(localized: "已删除本地快照")
    }

    /// 回滚到某个恢复前快照。
    private func rollbackAndReport(_ name: String) {
        let root = library.storageRoot
        busy = true
        busyText = String(localized: "正在回滚…")
        Task {
            defer { busy = false }
            do {
                try BackupService.rollbackToSnapshot(name: name, root: root)
                await MainActor.run {
                    self.library.reloadFromDisk()
                    self.reloadSnapshots()
                }
                self.message = String(localized: "已回滚到恢复前快照")
            } catch {
                self.message = error.localizedDescription
            }
        }
    }

    private func makeClient() throws -> WebDAVClient {
        let settings = NASBackupSettings(serverURL: serverURL, username: username,
                                         allowSelfSigned: allowSelfSigned)
        return try settings.client(password: password)
    }

    private func loadPassword() {
        guard !didLoadPassword else { return }
        didLoadPassword = true
        password = KeychainStore.string(service: keychainService, account: username)
    }

    private func savePassword() {
        KeychainStore.set(password, service: keychainService, account: username)
    }

    private func formatSize(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.0f KB", Double(bytes) / 1024) }
        return String(format: "%.1f MB", Double(bytes) / (1024 * 1024))
    }
}
