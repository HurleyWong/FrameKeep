import SwiftUI
import PhotosUI

struct StatsView: View {
    @Environment(Library.self) private var library
    @State private var pendingBytes: Int64 = 0
    @State private var showTrashSheet = false
    @State private var showBatchSizeSheet = false
    @State private var showSyncSheet = false
    @State private var confirmDeleteAll = false
    @State private var confirmReset = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    heroCard
                    breakdownCard
                    pendingTrashCard
                    cloudSyncCard
                    preferencesCard
                    libraryCard

                    Text("照片与视频仅在本机处理，开启 iCloud 后仅同步整理记录与统计数据。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 4)
                        .padding(.bottom, 12)
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .frame(maxWidth: 700)
                .frame(maxWidth: .infinity)
            }
            .background(Color.appGroupedBackground.ignoresSafeArea())
            .navigationTitle("统计")
            .largeNavigationTitle()
            .task(id: library.bin.map(\.id)) {
                pendingBytes = await library.totalSize(for: library.bin)
            }
            .sheet(isPresented: $showTrashSheet) {
                TrashSheetView().modifier(FailureAlert())
            }
            .sheet(isPresented: $showBatchSizeSheet) {
                BatchSizeSheet()
            }
            .sheet(isPresented: $showSyncSheet) {
                CloudSyncSheet()
            }
            .alert(
                library.demo ? "删除全部 \(library.bin.count) 个演示项目？" : "从系统照片删除全部 \(library.bin.count) 个项目？",
                isPresented: $confirmDeleteAll
            ) {
                Button("取消", role: .cancel) {}
                Button("确认删除", role: .destructive) {
                    library.markFirstDeletionConfirmed()
                    let ids = Set(library.bin.map(\.id))
                    Task { await library.commitDeletion(ids) }
                }
            } message: {
                Text(library.demo ? "不会修改你的系统照片图库。首次确认后，后续删除将直接生效。" : "这会从系统图库和所有相簿中删除这些项目，可在系统「最近删除」中找回。首次确认后，后续删除将直接调用系统确认，不再重复弹窗。")
            }
            .alert("重置已浏览记录？", isPresented: $confirmReset) {
                Button("重置", role: .destructive) { library.resetProgress() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将清空已浏览标记以便重新随机回顾。待删除清单与累计已清理统计不受影响。")
            }
        }
    }

    // MARK: - Hero Done-List Card

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("整理成就")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if library.demo {
                    Text("演示模式")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.appSecondaryFill, in: Capsule())
                } else if library.ledger.completedGroups > 0 {
                    Text("已完成 \(library.ledger.completedGroups) 组")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            HStack(spacing: 0) {
                metricBlock(
                    value: "\(library.totalTouchedCount)",
                    label: "已浏览"
                )
                Divider().frame(height: 36)
                metricBlock(
                    value: "\(library.ledger.totalDeletedCount)",
                    label: "已清理"
                )
                Divider().frame(height: 36)
                metricBlock(
                    value: Formatters.byteString(library.ledger.freedBytes),
                    label: "已释放"
                )
            }
            .accessibilityIdentifier("stats.hero")
        }
        .padding(20)
        .background(Color.appCardBackground, in: .rect(cornerRadius: 22, style: .continuous))
    }

    private func metricBlock(value: String, label: String) -> some View {
        VStack(spacing: 5) {
            Text(value)
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Photo & Video Progress Card

    private var breakdownCard: some View {
        VStack(spacing: 16) {
            progressRow(
                icon: "photo",
                title: "照片",
                reviewed: library.reviewedPhotoCount,
                total: library.allPhotos.count,
                deleted: library.ledger.deletedPhotoCount
            )
            Divider()
            progressRow(
                icon: "play.rectangle",
                title: "视频",
                reviewed: library.reviewedVideoCount,
                total: library.allVideos.count,
                deleted: library.ledger.deletedVideoCount
            )
        }
        .padding(20)
        .background(Color.appCardBackground, in: .rect(cornerRadius: 22, style: .continuous))
    }

    private func progressRow(icon: String, title: String, reviewed: Int, total: Int, deleted: Int) -> some View {
        let ratio: Double = total > 0 ? min(1, Double(reviewed) / Double(total)) : 0
        return VStack(spacing: 10) {
            HStack {
                Label(title, systemImage: icon)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("已浏览 \(reviewed) / \(total)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if deleted > 0 {
                    Text("· 已删 \(deleted)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.appTertiaryFill)
                    Capsule()
                        .fill(Color.primary.opacity(0.85))
                        .frame(width: max(ratio > 0 ? 6 : 0, geo.size.width * ratio))
                }
            }
            .frame(height: 6)
        }
    }

    // MARK: - Pending Trash Card

    private var pendingTrashCard: some View {
        let items = library.bin
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("待删除清单", systemImage: "trash")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(items.isEmpty ? Color.primary : Color.red)
                Spacer()
                if !items.isEmpty {
                    Text("\(items.count) 项 · 约 \(Formatters.byteString(pendingBytes))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .accessibilityIdentifier("stats.binCount")
                }
            }

            if items.isEmpty {
                Text("目前没有待删除的照片或视频。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(items.prefix(8)) { item in
                            Thumbnail(item: item)
                                .frame(width: 56, height: 56)
                                .clipShape(.rect(cornerRadius: 10, style: .continuous))
                        }
                        if items.count > 8 {
                            Text("+\(items.count - 8)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 56, height: 56)
                                .background(Color.appTertiaryFill, in: .rect(cornerRadius: 10, style: .continuous))
                        }
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        showTrashSheet = true
                    } label: {
                        Text("查看与恢复")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .foregroundStyle(.primary)
                            .background(Color.appTertiaryFill, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("stats.openTrash")

                    Button(role: .destructive) {
                        if library.needsFirstDeletionPrompt {
                            confirmDeleteAll = true
                        } else {
                            let ids = Set(library.bin.map(\.id))
                            Task { await library.commitDeletion(ids) }
                        }
                    } label: {
                        Text("全部删除")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .foregroundStyle(.white)
                            .background(.red, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(library.busy)
                    .accessibilityIdentifier("stats.deleteAll")
                }
            }
        }
        .padding(20)
        .background(Color.appCardBackground, in: .rect(cornerRadius: 22, style: .continuous))
    }

    // MARK: - iCloud Sync Card

    private var cloudSyncCard: some View {
        let sync = library.cloudSync
        let deviceCount = max(1, library.ledger.deviceStats.count)
        let logCount = library.ledger.operationLogs.count
        let badgeColor: Color = {
            switch sync.state {
            case .synced: .green
            case .syncing: .blue
            case .accountUnavailable, .failed: .orange
            default: .secondary
            }
        }()

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("iCloud 云同步", systemImage: sync.state.symbol)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(sync.state.badgeText)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(badgeColor)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(badgeColor.opacity(0.13), in: Capsule())
                    .accessibilityIdentifier("stats.icloudBadge")
            }

            if let last = sync.lastSyncedAt {
                Text("上次同步 \(last.formatted(.dateTime.locale(.china).month().day().hour().minute())) · \(deviceCount) 台设备 · \(logCount) 条记录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } else {
                Text("同步同一 Apple ID 下的整理进度、操作记录与清理统计（当前 \(deviceCount) 台设备 · \(logCount) 条记录）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            HStack(spacing: 10) {
                Button {
                    if sync.capabilities.hasAnyAutomaticTransport {
                        Task { await library.syncCloud(forcePull: true) }
                    } else {
                        showSyncSheet = true
                    }
                } label: {
                    HStack(spacing: 6) {
                        if sync.state.isBusy {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.caption.weight(.semibold))
                        }
                        Text(sync.state.isBusy ? "同步中…" : "立即同步")
                    }
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)
                    .foregroundStyle(.primary)
                    .background(Color.appTertiaryFill, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!sync.isEnabled || sync.state.isBusy)
                .accessibilityIdentifier("stats.syncNow")

                Button {
                    showSyncSheet = true
                } label: {
                    Text("记录与设置")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .foregroundStyle(Color.appBackground)
                        .background(Color.primary, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("stats.openSyncDetail")
            }
        }
        .padding(20)
        .background(Color.appCardBackground, in: .rect(cornerRadius: 22, style: .continuous))
    }

    // MARK: - Preferences Card

    private var preferencesCard: some View {
        @Bindable var library = library
        return VStack(spacing: 0) {
            Button {
                showBatchSizeSheet = true
            } label: {
                HStack {
                    Text("每组照片数量")
                        .font(.subheadline)
                    Spacer()
                    Text("\(library.batchSize) 张")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 18).padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("stats.batchSizeButton")

            Divider().padding(.leading, 18)

            HStack {
                Text("照片整理顺序")
                    .font(.subheadline)
                Spacer()
                Picker("照片整理顺序", selection: $library.photoSort) {
                    ForEach(PhotoSortOrder.allCases) { order in
                        Text(order.rawValue).tag(order)
                    }
                }
                .labelsHidden()
                .tint(.secondary)
            }
            .padding(.horizontal, 18).padding(.vertical, 12)

            Divider().padding(.leading, 18)

            HStack {
                Text("视频刷看顺序")
                    .font(.subheadline)
                Spacer()
                Picker("视频刷看顺序", selection: $library.videoSort) {
                    ForEach(VideoSortOrder.allCases) { order in
                        Text(order.rawValue).tag(order)
                    }
                }
                .labelsHidden()
                .tint(.secondary)
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
        }
        .background(Color.appCardBackground, in: .rect(cornerRadius: 22, style: .continuous))
    }

    // MARK: - Library & Reset Card

    private var libraryCard: some View {
        VStack(spacing: 0) {
            if library.demo {
                VStack(spacing: 10) {
                    ConnectButton()
                    Button("重新体验演示") { library.showDemo() }
                        .font(.subheadline.weight(.medium))
                }
                .padding(18)
            } else {
                HStack {
                    Text("照片权限")
                        .font(.subheadline)
                    Spacer()
                    Text(library.status == .limited ? "部分照片" : "完整图库")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 18).padding(.vertical, 14)

                #if os(iOS)
                if library.status == .limited {
                    Divider().padding(.leading, 18)
                    Button {
                        chooseMore()
                    } label: {
                        HStack {
                            Text("更改所选照片").font(.subheadline)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 18).padding(.vertical, 14)
                    }
                    .buttonStyle(.plain)
                }
                #endif

                Divider().padding(.leading, 18)
                Button {
                    Task { await library.reload() }
                } label: {
                    HStack {
                        Text("刷新系统图库").font(.subheadline)
                        Spacer()
                        if library.loading { ProgressView().controlSize(.small) }
                    }
                    .padding(.horizontal, 18).padding(.vertical, 14)
                }
                .buttonStyle(.plain)
            }

            Divider().padding(.leading, 18)

            Button(role: .destructive) {
                confirmReset = true
            } label: {
                HStack {
                    Text("重置已浏览记录")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                    Spacer()
                }
                .padding(.horizontal, 18).padding(.vertical, 14)
            }
            .buttonStyle(.plain)
        }
        .background(Color.appCardBackground, in: .rect(cornerRadius: 22, style: .continuous))
    }

    #if os(iOS)
    private func chooseMore() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              var controller = scene.keyWindow?.rootViewController else { return }
        while let next = controller.presentedViewController { controller = next }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: controller)
    }
    #endif
}
