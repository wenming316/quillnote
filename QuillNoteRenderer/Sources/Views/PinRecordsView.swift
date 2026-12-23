import SwiftUI

/// 已固定证书指纹地址的管理列表：按地址分组展示，可逐条或整地址移除。
struct PinRecordsView: View {
    let records: [CertificatePinStore.CertPin]
    let onRemove: (String, String) -> Void

    /// 地址分组（用显式类型，避免对元组使用 keypath）。
    private struct Group: Identifiable {
        let key: String
        let pins: [CertificatePinStore.CertPin]
        var id: String { key }
    }

    /// 按地址分组，保持插入顺序（先出现的地址在前）。
    private var grouped: [Group] {
        var order: [String] = []
        var map: [String: [CertificatePinStore.CertPin]] = [:]
        for record in records {
            if map[record.key] == nil { order.append(record.key) }
            map[record.key, default: []].append(record)
        }
        return order.map { Group(key: $0, pins: map[$0] ?? []) }
    }

    var body: some View {
        List {
            ForEach(grouped) { group in
                Section {
                    ForEach(group.pins) { pin in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(pin.sha256)
                                .font(.caption2)
                                .monospaced()
                                .textSelection(.enabled)
                            if !pin.label.isEmpty {
                                Text(pin.label)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                onRemove(pin.key, pin.sha256)
                            } label: {
                                Label(String(localized: "移除"), systemImage: "trash")
                            }
                        }
                    }
                } header: {
                    HStack {
                        Image(systemName: "lock.shield")
                        Text(group.key)
                    }
                }
            }
        }
        .navigationTitle(String(localized: "已固定证书地址"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
