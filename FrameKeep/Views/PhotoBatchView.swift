import SwiftUI

struct PhotoBatchView: View {
    let initialPackID: UUID
    let onClose: () -> Void

    @Environment(Library.self) private var library

    @State private var activePackID: UUID
    @State private var currentIndex = 0
    @State private var isZoomed = false
    @State private var isPlayingDynamic = false
    @State private var scrollTrigger = UUID()
    @State private var deleteTrigger = UUID()
    @State private var dynamicPlayTrigger = UUID()

    @State private var dayAnchor: Media?
    @State private var locationAnchor: Media?
    @State private var resolvedPlaceName: String?
    @State private var sharePayload: SharePayload?
    @State private var sharing = false
    @State private var showTrashSheet = false
    @State private var confirmBatchDelete = false

    @State private var showUndoToast = false
    @State private var undoToastTask: Task<Void, Never>?
    @State private var impactTrigger = 0
    @State private var selectionTrigger = 0
    @State private var inFlight = false

    init(initialPackID: UUID, onClose: @escaping () -> Void) {
        self.initialPackID = initialPackID
        self.onClose = onClose
        _activePackID = State(initialValue: initialPackID)
    }

    var body: some View {
        let batch = library.items(in: activePackID)
        let batchDeleted = library.deletedItems(in: activePackID)
        let hasActiveGroup = !batch.isEmpty || !batchDeleted.isEmpty
        let totalSlides = hasActiveGroup ? batch.count + 1 : 0
        let safeIndex = min(currentIndex, max(0, totalSlides - 1))
        let activePhoto: Media? = safeIndex < batch.count ? batch[safeIndex] : nil

        VStack(spacing: 0) {
            topBar(activePhoto: activePhoto)
                .opacity(isZoomed ? 0.18 : 1)

            if hasActiveGroup {
                ZoomablePhotoPager(
                    items: batch,
                    currentIndex: $currentIndex,
                    isZoomed: $isZoomed,
                    isPlayingDynamic: $isPlayingDynamic,
                    scrollTrigger: scrollTrigger,
                    deleteTrigger: deleteTrigger,
                    dynamicPlayTrigger: dynamicPlayTrigger,
                    onSwipeDelete: { item in
                        commitSwipeDelete(item)
                    },
                    summaryContent: {
                        summaryCard(keptCount: batch.count, deleted: batchDeleted)
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                footer(batch: batch, safeIndex: safeIndex, activePhoto: activePhoto)
                    .opacity(isZoomed ? 0 : 1)
                    .allowsHitTesting(!isZoomed)
            } else {
                emptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        // Keyboard shortcuts for iPadOS Magic Keyboard & macOS
        .background {
            Group {
                Button("") { stepPhoto(by: -1, totalSlides: totalSlides) }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                Button("") { stepPhoto(by: 1, totalSlides: totalSlides) }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                Button("") {
                    if activePhoto != nil, !inFlight, !library.busy {
                        deleteTrigger = UUID()
                    }
                }
                .keyboardShortcut(.upArrow, modifiers: [])
                Button("") {
                    if activePhoto != nil, !inFlight, !library.busy {
                        deleteTrigger = UUID()
                    }
                }
                .keyboardShortcut(.delete, modifiers: [])
                Button("") {
                    if let activePhoto, activePhoto.isDynamic {
                        dynamicPlayTrigger = UUID()
                    }
                }
                .keyboardShortcut(.space, modifiers: [])
                Button("") {
                    if let activePhoto { toggleFavorite(activePhoto) }
                }
                .keyboardShortcut("l", modifiers: [])
                Button("") {
                    if library.canUndo { undoLast() }
                }
                .keyboardShortcut("z", modifiers: .command)
                Button("") { onClose() }
                    .keyboardShortcut(.escape, modifiers: [])
            }
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .overlay(alignment: .top) {
            if showUndoToast && library.canUndo {
                undoToast
                    .padding(.top, 56)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: impactTrigger)
        .sensoryFeedback(.selection, trigger: selectionTrigger)
        .onChange(of: activePackID) {
            currentIndex = 0
            isZoomed = false
            isPlayingDynamic = false
            scrollTrigger = UUID()
        }
        .onChange(of: batch.count) { _, newCount in
            if currentIndex > newCount {
                currentIndex = newCount
            }
        }
        .task(id: activePhoto?.id) {
            guard let activePhoto else { resolvedPlaceName = nil; return }
            resolvedPlaceName = LocationResolver.shared.cachedShortName(for: activePhoto)
            if activePhoto.location != nil && resolvedPlaceName == nil {
                resolvedPlaceName = await LocationResolver.shared.resolve(for: activePhoto)?.shortName
            }
        }
        .sheet(item: $dayAnchor) { DaySheetView(anchor: $0) }
        .sheet(item: $locationAnchor) { PhotoLocationSheet(item: $0) }
        .sharePresenter(payload: $sharePayload)
        .sheet(isPresented: $showTrashSheet) { TrashSheetView().modifier(FailureAlert()) }
        .alert(
            library.demo ? "删除这 \(batchDeleted.count) 张演示照片？" : "从系统照片删除这 \(batchDeleted.count) 张？",
            isPresented: $confirmBatchDelete
        ) {
            Button("取消", role: .cancel) {}
            Button("确认删除", role: .destructive) {
                library.markFirstDeletionConfirmed()
                let ids = Set(batchDeleted.map(\.id))
                Task { await library.commitDeletion(ids) }
            }
        } message: {
            Text(library.demo ? "仅移除演示照片，不会修改你的系统图库。首次确认后，后续删除将直接生效。" : "将从系统照片和所有相簿中删除，可在系统「最近删除」中找回。首次确认后，后续删除将直接调用系统确认，不再重复弹窗。")
        }
    }

    private func stepPhoto(by delta: Int, totalSlides: Int) {
        guard !isZoomed, totalSlides > 0 else { return }
        let next = min(max(0, currentIndex + delta), totalSlides - 1)
        if next != currentIndex {
            selectionTrigger += 1
            currentIndex = next
            scrollTrigger = UUID()
        }
    }

    // MARK: - Minimal Dark Top Bar

    private func topBar(activePhoto: Media?) -> some View {
        HStack(spacing: 10) {
            Button {
                selectionTrigger += 1
                onClose()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.left")
                        .font(.subheadline.weight(.semibold))
                    Text("相册")
                        .font(.subheadline.weight(.medium))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 13)
                .frame(height: 36)
                .floating(Capsule(), onImage: true)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("photo.back")
            .accessibilityLabel("返回随机相册")

            if let activePhoto, activePhoto.isDynamic {
                let isLive = activePhoto.isLive
                let isLoop = activePhoto.isLoopingVideoImage
                let playingIcon = isLive ? "livephoto.play" : "pause.circle.fill"
                let idleIcon = isLive ? "livephoto" : (isLoop ? "repeat.circle" : "play.circle")
                let playingTitle = isLive ? "实况播放中" : (isLoop ? "循环播放中" : "动图播放中")
                let idleTitle = isLive ? "实况" : (isLoop ? "循环" : "GIF")
                let badgeID = isLive ? "photo.liveBadge" : (isLoop ? "photo.loopBadge" : "photo.gifBadge")

                Button {
                    dynamicPlayTrigger = UUID()
                } label: {
                    let pill = HStack(spacing: 5) {
                        Image(systemName: isPlayingDynamic ? playingIcon : idleIcon)
                            .font(.caption.weight(.semibold))
                        Text(isPlayingDynamic ? playingTitle : idleTitle)
                            .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 11)
                    .frame(height: 32)

                    if isPlayingDynamic {
                        pill
                            .foregroundStyle(Color.black)
                            .background(Color.white, in: Capsule())
                    } else {
                        pill
                            .foregroundStyle(Color.white)
                            .floating(Capsule(), onImage: true)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(badgeID)
                .accessibilityLabel(isPlayingDynamic ? "停止播放" : "播放\(idleTitle)")
            }

            Spacer()

            if library.loading || library.busy {
                ProgressView()
                    .tint(.white)
                    .controlSize(.small)
            }

            if !library.bin.isEmpty {
                Button { showTrashSheet = true } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "trash")
                            .font(.caption.weight(.semibold))
                        Text("\(library.bin.count)")
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(.red.opacity(0.84), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("photo.binBadge")
                .accessibilityLabel("待删除 \(library.bin.count) 项")
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    // MARK: - Group Summary Card (Slide N + 1)

    private func summaryCard(keptCount: Int, deleted: [Media]) -> some View {
        VStack(spacing: 22) {
            Spacer(minLength: 10)

            Image(systemName: deleted.isEmpty ? "sparkles" : "checkmark.circle")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.white)

            VStack(spacing: 6) {
                Text("本组已浏览完毕")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                Text("保留 \(keptCount) 张 · 待删 \(deleted.count) 张")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.6))
                    .monospacedDigit()
            }

            if !deleted.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("本组待删除（轻点可恢复）")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.55))
                        .padding(.horizontal, 4)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(deleted) { item in
                                Button {
                                    selectionTrigger += 1
                                    library.restore([item.id])
                                } label: {
                                    Thumbnail(item: item)
                                        .frame(width: 68, height: 68)
                                        .clipShape(.rect(cornerRadius: 12, style: .continuous))
                                        .overlay(alignment: .topTrailing) {
                                            Image(systemName: "arrow.uturn.backward.circle.fill")
                                                .font(.callout)
                                                .symbolRenderingMode(.palette)
                                                .foregroundStyle(.white, .black.opacity(0.75))
                                                .padding(4)
                                        }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("恢复照片")
                            }
                        }
                        .padding(.horizontal, 2)
                    }
                }
                .padding(.horizontal, 20)
            }

            Spacer(minLength: 10)

            VStack(spacing: 10) {
                if !deleted.isEmpty {
                    Button(role: .destructive) {
                        if library.needsFirstDeletionPrompt {
                            confirmBatchDelete = true
                        } else {
                            let ids = Set(deleted.map(\.id))
                            Task { await library.commitDeletion(ids) }
                        }
                    } label: {
                        Text("确认删除这 \(deleted.count) 张")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                            .foregroundStyle(.white)
                            .background(.red, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(library.busy)
                    .accessibilityIdentifier("photo.confirmBatchDelete")
                }

                Button {
                    selectionTrigger += 1
                    if let nextID = library.completePack(activePackID, replaceWithNext: true) {
                        activePackID = nextID
                    } else {
                        onClose()
                    }
                } label: {
                    Text("下一组 \(library.batchSize) 张")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .foregroundStyle(deleted.isEmpty ? Color.black : Color.white)
                        .background(
                            deleted.isEmpty ? Color.white : Color.white.opacity(0.14),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .disabled(library.busy)
                .accessibilityIdentifier("photo.completeBatch")

                Button {
                    selectionTrigger += 1
                    library.completePack(activePackID, replaceWithNext: false)
                    onClose()
                } label: {
                    Text("返回并换三组")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white.opacity(0.65))
                        .frame(height: 36)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 22)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.10), in: .rect(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(.white.opacity(0.09), lineWidth: 0.8)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("photo.summaryCard")
    }

    // MARK: - Quiet Dark Footer

    private func footer(batch: [Media], safeIndex: Int, activePhoto: Media?) -> some View {
        VStack(spacing: 12) {
            Group {
                if batch.count <= 15 {
                    HStack(spacing: 5) {
                        ForEach(0..<max(1, batch.count), id: \.self) { idx in
                            Capsule()
                                .fill(idx == safeIndex ? Color.white : Color.white.opacity(0.24))
                                .frame(width: idx == safeIndex ? 18 : 6, height: 5)
                                .animation(.snappy(duration: 0.22), value: safeIndex)
                        }
                    }
                } else {
                    let fraction = CGFloat(min(safeIndex + 1, batch.count)) / CGFloat(max(1, batch.count))
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.20))
                            Capsule()
                                .fill(Color.white)
                                .frame(width: max(12, geo.size.width * fraction))
                                .animation(.snappy(duration: 0.22), value: safeIndex)
                        }
                    }
                    .frame(width: 120, height: 4)
                }
            }
            .padding(.top, 6)

            if let item = activePhoto {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Button {
                            if item.date != nil { dayAnchor = item }
                        } label: {
                            HStack(spacing: 4) {
                                Text(item.day)
                                if !item.time.isEmpty {
                                    Text("·")
                                    Text(item.time)
                                }
                                if item.date != nil {
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.semibold))
                                        .opacity(0.55)
                                }
                            }
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.78))
                        }
                        .buttonStyle(.plain)
                        .disabled(item.date == nil)
                        .accessibilityIdentifier("photo.dayButton")

                        Button {
                            locationAnchor = item
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: item.location != nil ? "mappin.and.ellipse" : "mappin.slash")
                                    .font(.caption2.weight(.semibold))
                                Text(item.location != nil ? (resolvedPlaceName ?? "查看拍摄地点") : "无拍摄地点")
                                    .lineLimit(1)
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .opacity(0.55)
                            }
                            .font(.caption)
                            .foregroundStyle(.white.opacity(item.location != nil ? 0.66 : 0.38))
                            .padding(.vertical, 3)
                            .padding(.trailing, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("photo.locationButton")
                    }

                    Spacer()

                    Text("\(safeIndex + 1) / \(batch.count)")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.75))
                        .monospacedDigit()
                        .accessibilityIdentifier("photo.counter")
                }
                .padding(.horizontal, 24)
                .frame(maxWidth: 720)

                HStack(spacing: 28) {
                    let fav = library.favorites.contains(item.id)
                    MinimalIconButton(
                        title: fav ? "取消喜欢" : "喜欢",
                        icon: fav ? "heart.fill" : "heart",
                        onImage: true,
                        tint: fav ? .pink : .white,
                        size: 46
                    ) {
                        toggleFavorite(item)
                    }
                    .accessibilityIdentifier("photo.favorite")

                    Button {
                        share(item)
                    } label: {
                        Group {
                            if sharing {
                                ProgressView().tint(.white).controlSize(.small)
                            } else {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.system(size: 18, weight: .medium))
                                    .foregroundStyle(.white)
                            }
                        }
                        .frame(width: 46, height: 46)
                        .floating(Circle(), onImage: true)
                    }
                    .buttonStyle(.plain)
                    .disabled(sharing)
                    .accessibilityLabel("分享")
                    .accessibilityIdentifier("photo.share")

                    MinimalIconButton(
                        title: "移入待删除",
                        icon: "trash",
                        onImage: true,
                        tint: .red,
                        size: 46
                    ) {
                        guard !inFlight, !library.busy else { return }
                        deleteTrigger = UUID()
                    }
                    .disabled(inFlight || library.busy)
                    .accessibilityIdentifier("photo.delete")
                }
                .padding(.top, 2)

                #if os(macOS)
                Text(item.isDynamic ? "长按或按空格播放 · 双击/⌘+缩放 · ← → 浏览 · ↑/Delete 删除" : "← → 浏览 · 双击/触控板缩放 · ↑ 或 Delete 删除")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.35))
                    .padding(.bottom, 10)
                #else
                Text(item.isDynamic ? "长按播放 · 双指或双击缩放 · 上滑删除" : "左右滑动浏览 · 双指或双击缩放 · 上滑删除")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.35))
                    .padding(.bottom, 8)
                #endif
            } else {
                Text("向右滑回上一张，或点击开始下一组")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.4))
                    .padding(.vertical, 14)
            }
        }
    }

    // MARK: - Floating Undo Toast

    private var undoToast: some View {
        HStack(spacing: 12) {
            Text("已移入待删除")
                .font(.subheadline)
                .foregroundStyle(.white)
            Button("撤销") {
                undoLast()
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.yellow)
            .accessibilityIdentifier("photo.undo")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .floating(Capsule(), onImage: true)
    }

    // MARK: - Empty State

    private var emptyState: some View {
        ContentUnavailableView {
            Label("这一组已经处理完", systemImage: "checkmark.circle")
                .foregroundStyle(.white)
        } description: {
            Text("返回相册页继续选择下一组照片。")
                .foregroundStyle(.white.opacity(0.65))
        } actions: {
            Button("返回相册页") { onClose() }
                .callToAction()
        }
    }

    // MARK: - Actions

    private func commitSwipeDelete(_ item: Media) {
        guard !inFlight else { return }
        inFlight = true
        impactTrigger += 1
        Task {
            let ok = await library.perform(.trash, on: item.id, inPack: activePackID)
            inFlight = false
            if ok {
                presentUndoToast()
            }
        }
    }

    private func toggleFavorite(_ item: Media) {
        let nextValue = !library.favorites.contains(item.id)
        selectionTrigger += 1
        Task { await library.perform(.favorite(nextValue), on: item.id, inPack: activePackID) }
    }

    private func share(_ item: Media) {
        guard !sharing else { return }
        sharing = true
        Task {
            let items = await PhotoService.loadShareItems(for: item)
            sharing = false
            if !items.isEmpty {
                sharePayload = SharePayload(items: items)
            }
        }
    }

    private func presentUndoToast() {
        undoToastTask?.cancel()
        withAnimation(.snappy) { showUndoToast = true }
        undoToastTask = Task {
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { showUndoToast = false }
        }
    }

    private func undoLast() {
        undoToastTask?.cancel()
        withAnimation(.easeOut(duration: 0.15)) { showUndoToast = false }
        Task {
            if let restoredID = await library.undo(),
               let idx = library.items(in: activePackID).firstIndex(where: { $0.id == restoredID }) {
                selectionTrigger += 1
                currentIndex = idx
                scrollTrigger = UUID()
            }
        }
    }
}
