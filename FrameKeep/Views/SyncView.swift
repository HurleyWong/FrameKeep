import SwiftUI
import UniformTypeIdentifiers

struct CloudSyncSheet: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss

    @State private var showExporter = false
    @State private var exportDocument: FrameKeepSyncDocument?
    @State private var showImporter = false
    @State private var statusBanner: String?
    @State private var errorBanner: String?

    var body: some View {
        @Bindable var sync = library.cloudSync

        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let statusBanner {
                        bannerView(text: statusBanner, icon: "checkmark.circle.fill", tint: .green)
                    }
                    if let errorBanner {
                        bannerView(text: errorBanner, icon: "exclamationmark.triangle.fill", tint: .orange)
                    }

                    syncStatusCard(sync: sync)
                    manualFileSyncCard
                    devicesCard
                    operationLogsCard
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
            }
            .background(Color.appGroupedBackground.ignoresSafeArea())
            .navigationTitle("iCloud 云同步与记录")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .accessibilityIdentifier("sync.close")
                }
            }
            .fileExporter(
                isPresented: $showExporter,
                document: exportDocument,
                contentType: .json,
                defaultFilename: "拾影-云同步记录"
            ) { result in
                switch result {
                case .success:
                    library.cloudSync.markManualFileSynced()
                    errorBanner = nil
                    statusBanner = "已保存云同步记录文件，可在其他设备导入合并。"
                case .failure(let error):
                    errorBanner = "导出失败：\(error.localizedDescription)"
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                handleImport(result)
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 560)
        #endif
    }

    // MARK: - Status Banner

    private func bannerView(text: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(tint)
            Text(text)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(tint.opacity(0.12), in: .rect(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Card 1: iCloud Sync Status & Toggle

    private func syncStatusCard(sync: CloudSyncManager) -> some View {
        @Bindable var sync = sync
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: sync.state.symbol)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(statusTint(for: sync.state))
                VStack(alignment: .leading, spacing: 2) {
                    Text("同一 Apple ID 自动云同步")
                        .font(.subheadline.weight(.semibold))
                    Text(sync.activeChannelsDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(sync.state.badgeText)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(statusTint(for: sync.state))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(statusTint(for: sync.state).opacity(0.13), in: Capsule())
            }

            Divider()

            Toggle(isOn: $sync.isEnabled) {
                Text("启用云同步")
                    .font(.subheadline)
            }
            .accessibilityIdentifier("sync.toggle")

            HStack {
                Text("当前设备")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Label(sync.device.name, systemImage: platformSymbol(sync.device.platform))
                    .font(.subheadline.weight(.medium))
            }

            HStack {
                Text("上次同步")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(lastSyncFormatted(sync.lastSyncedAt))
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
            }

            if let detailNote = syncDetailMessage(for: sync.state) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 1)
                    Text(detailNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.appTertiaryFill.opacity(0.65), in: .rect(cornerRadius: 12, style: .continuous))
            }

            if sync.capabilities.hasAnyAutomaticTransport {
                Button {
                    Task {
                        errorBanner = nil
                        await library.syncCloud(forcePull: true)
                        if case .synced = library.cloudSync.state {
                            statusBanner = "已完成与 iCloud 的双向同步与合并。"
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        if sync.state.isBusy {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                        }
                        Text(sync.state.isBusy ? "正在同步…" : "立即同步")
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .foregroundStyle(Color.appBackground)
                    .background(Color.primary, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!sync.isEnabled || sync.state.isBusy)
                .accessibilityIdentifier("sync.triggerButton")
            }
        }
        .padding(18)
        .background(Color.appCardBackground, in: .rect(cornerRadius: 22, style: .continuous))
    }

    // MARK: - Card 2: iCloud Drive File Export & CRDT Merge

    private var manualFileSyncCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("iCloud 云盘文件同步", systemImage: "folder.badge.person.crop")
                .font(.subheadline.weight(.semibold))

            Text("将当前整理记录、操作日志和统计导出到 iCloud 云盘，或在另一台 iPhone / iPad / Mac 上导入并智能合并（多端离线数据自动累加，不丢失、不重复统计）。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Button {
                    exportDocument = library.exportSyncDocument()
                    showExporter = true
                } label: {
                    Label("导出同步文件", systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .foregroundStyle(.primary)
                        .background(Color.appTertiaryFill, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("sync.exportFile")

                Button {
                    showImporter = true
                } label: {
                    Label("导入并合并", systemImage: "square.and.arrow.down")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .foregroundStyle(Color.appBackground)
                        .background(Color.primary, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("sync.importFile")
            }
        }
        .padding(18)
        .background(Color.appCardBackground, in: .rect(cornerRadius: 22, style: .continuous))
    }

    // MARK: - Card 3: Synced Devices Breakdown

    private var devicesCard: some View {
        let devices = library.ledger.sortedDeviceStats
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("设备统计分布", systemImage: "laptopcomputer.and.iphone")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(devices.count) 台")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            if devices.isEmpty {
                Text("暂无设备统计记录。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(devices.enumerated()), id: \.element.id) { idx, stat in
                        if idx > 0 { Divider().padding(.leading, 36) }
                        HStack(spacing: 12) {
                            Image(systemName: stat.platformSymbol)
                                .font(.body.weight(.medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 24)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(stat.deviceName)
                                        .font(.subheadline.weight(.medium))
                                    if stat.deviceID == library.cloudSync.device.id {
                                        Text("本机")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.appTertiaryFill, in: Capsule())
                                    }
                                }
                                Text("清理 \(stat.totalDeletedCount) 项 · 释放 \(Formatters.byteString(stat.freedBytes)) · 完成 \(stat.completedGroups) 组")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }

                            Spacer()
                        }
                        .padding(.vertical, 10)
                    }
                }
            }
        }
        .padding(18)
        .background(Color.appCardBackground, in: .rect(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sync.devicesCard")
    }

    // MARK: - Card 4: Synced Operation History

    private var operationLogsCard: some View {
        let logs = library.ledger.operationLogs
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("操作记录", systemImage: "clock.arrow.circlepath")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if !logs.isEmpty {
                    Text("最近 \(logs.count) 条")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            if logs.isEmpty {
                Text("整理照片或视频后，每次分组完成、移入待删、恢复与清理都会自动记录并随 iCloud 同步。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(logs.prefix(40).enumerated()), id: \.element.id) { idx, entry in
                        if idx > 0 { Divider().padding(.leading, 36) }
                        HStack(alignment: .center, spacing: 12) {
                            Image(systemName: entry.kind.symbol)
                                .font(.callout)
                                .foregroundStyle(logTint(for: entry.kind))
                                .frame(width: 24)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(entry.kind.rawValue)
                                        .font(.subheadline.weight(.medium))
                                    if !entry.detail.isEmpty {
                                        Text(entry.detail)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                HStack(spacing: 6) {
                                    Text(entry.deviceName)
                                    Text("·")
                                    Text(entry.timestamp.formatted(.dateTime.locale(.china).month().day().hour().minute()))
                                        .monospacedDigit()
                                }
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            }

                            Spacer()

                            if entry.freedBytes > 0 {
                                Text("+\(Formatters.byteString(entry.freedBytes))")
                                    .font(.caption2.weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(.green)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.green.opacity(0.12), in: Capsule())
                            }
                        }
                        .padding(.vertical, 9)
                    }
                }
            }
        }
        .padding(18)
        .background(Color.appCardBackground, in: .rect(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sync.logsCard")
    }

    // MARK: - Helpers

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let summary = try library.importAndMergeSyncData(data)
                errorBanner = nil
                statusBanner = "合并完成：\(summary.deviceCount) 台设备，累计清理 \(summary.totalDeletedCount) 项（释放 \(Formatters.byteString(summary.freedBytes))），\(summary.operationLogCount) 条操作记录。"
            } catch {
                errorBanner = "无法解析同步文件：\(error.localizedDescription)"
            }
        case .failure(let error):
            errorBanner = "导入失败：\(error.localizedDescription)"
        }
    }

    private func statusTint(for state: CloudSyncState) -> Color {
        switch state {
        case .synced: .green
        case .syncing: .blue
        case .manualFileOnly, .idle, .disabled: .secondary
        case .accountUnavailable, .failed: .orange
        }
    }

    private func logTint(for kind: OperationLogEntry.Kind) -> Color {
        switch kind {
        case .completeGroup: .green
        case .stageTrash, .commitDelete: .red
        case .restore: .blue
        case .favorite: .pink
        case .resetProgress: .orange
        }
    }

    private func platformSymbol(_ platform: String) -> String {
        switch platform {
        case "Mac": "laptopcomputer"
        case "iPad": "ipad"
        default: "iphone"
        }
    }

    private func lastSyncFormatted(_ date: Date?) -> String {
        guard let date else { return "尚未同步" }
        return date.formatted(.dateTime.locale(.china).month().day().hour().minute())
    }

    private func syncDetailMessage(for state: CloudSyncState) -> String? {
        switch state {
        case .manualFileOnly(let msg), .accountUnavailable(let msg), .failed(let msg):
            return msg
        default:
            return nil
        }
    }
}
