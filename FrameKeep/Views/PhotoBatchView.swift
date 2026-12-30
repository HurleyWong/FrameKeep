import SwiftUI

struct PhotoBatchView: View {
    private enum DragAxis { case none, horizontal, verticalUp }

    let initialPackID: UUID
    let onClose: () -> Void

    @Environment(Library.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var activePackID: UUID
    @State private var currentIndex = 0
    @State private var dragAxis: DragAxis = .none
    @State private var horizontalDrag: CGFloat = 0
    @State private var verticalDrag: CGFloat = 0
    @State private var flyingOutID: String?
    @State private var heartBurstID: String?

    @State private var fullPhoto: Media?
    @State private var dayAnchor: Media?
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
            topBar(batch: batch, safeIndex: safeIndex)

            if hasActiveGroup {
                stage(
                    batch: batch,
                    batchDeleted: batchDeleted,
                    safeIndex: safeIndex,
                    totalSlides: totalSlides
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                footer(batch: batch, safeIndex: safeIndex, activePhoto: activePhoto)
            } else {
                emptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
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
            dragAxis = .none
            horizontalDrag = 0
            verticalDrag = 0
            flyingOutID = nil
        }
        .onChange(of: batch.count) { _, newCount in
            if currentIndex > newCount {
                currentIndex = newCount
            }
        }
        .fullScreenCover(item: $fullPhoto) { Viewer(item: $0) }
        .sheet(item: $dayAnchor) { DaySheetView(anchor: $0) }
        .sheet(item: $sharePayload) { ActivityShareSheet(items: $0.items) }
        .sheet(isPresented: $showTrashSheet) { TrashSheetView().modifier(FailureAlert()) }
        .alert(
            library.demo ? "删除这 \(batchDeleted.count) 张演示照片？" : "从系统照片删除这 \(batchDeleted.count) 张？",
            isPresented: $confirmBatchDelete
        ) {
            Button("取消", role: .cancel) {}
            Button("确认删除", role: .destructive) {
                let ids = Set(batchDeleted.map(\.id))
                Task { await library.commitDeletion(ids) }
            }
        } message: {
            Text(library.demo ? "仅移除演示照片，不会修改你的系统图库。" : "将从系统照片和所有相簿中删除，可在系统「最近删除」中找回。")
        }
    }

    // MARK: - Minimal Dark Top Bar

    private func topBar(batch: [Media], safeIndex: Int) -> some View {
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

    // MARK: - Horizontal Browse + Vertical Swipe-Up Delete Stage (Pure Black Canvas)

    private func stage(
        batch: [Media],
        batchDeleted: [Media],
        safeIndex: Int,
        totalSlides: Int
    ) -> some View {
        GeometryReader { geo in
            let cardWidth = max(240, geo.size.width - 28)
            let cardHeight = max(240, geo.size.height - 12)
            let step = cardWidth + 14
            let visibleStart = max(0, safeIndex - 1)
            let visibleEnd = min(totalSlides - 1, safeIndex + 1)

            ZStack {
                Color.black

                ForEach(visibleStart...visibleEnd, id: \.self) { idx in
                    let isCurrent = idx == safeIndex
                    let isSummary = idx == batch.count
                    let baseOffset = CGFloat(idx - safeIndex) * step + horizontalDrag
                    let distanceFactor = min(1, abs(baseOffset) / max(1, step))
                    let cardScale = 1 - distanceFactor * 0.05

                    Group {
                        if isSummary {
                            summaryCard(keptCount: batch.count, deleted: batchDeleted)
                                .frame(width: cardWidth, height: cardHeight)
                        } else {
                            let item = batch[idx]
                            let isFlying = flyingOutID == item.id
                            let lift = isCurrent ? (isFlying ? -geo.size.height : verticalDrag) : 0
                            let deleteProgress = isCurrent ? min(1, max(0, -verticalDrag / 115)) : 0

                            photoCard(
                                item: item,
                                isCurrent: isCurrent,
                                deleteProgress: deleteProgress
                            )
                            .frame(width: cardWidth, height: cardHeight)
                            .scaleEffect(isCurrent ? (1 - deleteProgress * 0.07) : 1)
                            .offset(y: reduceMotion ? 0 : lift)
                            .opacity(isFlying ? 0 : (isCurrent ? (1 - deleteProgress * 0.28) : 1))
                        }
                    }
                    .scaleEffect(reduceMotion ? 1 : cardScale)
                    .opacity(1 - distanceFactor * 0.25)
                    .offset(x: baseOffset)
                    .zIndex(isCurrent ? 2 : 1)
                    .accessibilityHidden(!isCurrent)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { value in
                        guard !inFlight else { return }
                        let tx = value.translation.width
                        let ty = value.translation.height
                        if dragAxis == .none {
                            if abs(tx) >= abs(ty) {
                                dragAxis = .horizontal
                            } else if ty < 0 && safeIndex < batch.count {
                                dragAxis = .verticalUp
                            } else {
                                return
                            }
                        }

                        switch dragAxis {
                        case .horizontal:
                            let atLeftEdge = safeIndex == 0 && tx > 0
                            let atRightEdge = safeIndex == totalSlides - 1 && tx < 0
                            horizontalDrag = (atLeftEdge || atRightEdge) ? tx * 0.26 : tx
                        case .verticalUp:
                            verticalDrag = min(0, ty)
                        case .none:
                            break
                        }
                    }
                    .onEnded { value in
                        let axis = dragAxis
                        dragAxis = .none

                        switch axis {
                        case .horizontal:
                            let tx = value.translation.width
                            let predicted = value.predictedEndTranslation.width
                            var target = safeIndex
                            if (tx < -55 || predicted < -cardWidth * 0.45) && safeIndex < totalSlides - 1 {
                                target = safeIndex + 1
                            } else if (tx > 55 || predicted > cardWidth * 0.45) && safeIndex > 0 {
                                target = safeIndex - 1
                            }
                            if target != safeIndex { selectionTrigger += 1 }
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                                currentIndex = target
                                horizontalDrag = 0
                            }
                        case .verticalUp:
                            let ty = value.translation.height
                            let predicted = value.predictedEndTranslation.height
                            if safeIndex < batch.count, (-ty >= 92 || -predicted >= 190) {
                                triggerSwipeDelete(batch[safeIndex])
                            } else {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                                    verticalDrag = 0
                                }
                            }
                        case .none:
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                                horizontalDrag = 0
                                verticalDrag = 0
                            }
                        }
                    }
            )
        }
    }

    private func photoCard(item: Media, isCurrent: Bool, deleteProgress: CGFloat) -> some View {
        ZStack {
            Color.black

            Picture(item: item, pixels: 1800, fit: true, cornerRadius: 16, darkPlaceholder: true)

            // Subtle media badge (only for Live / GIF)
            if item.isLive || item.isAnimated {
                VStack {
                    HStack {
                        if item.isLive {
                            Label("实况", systemImage: "livephoto")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9).padding(.vertical, 5)
                                .background(.black.opacity(0.55), in: Capsule())
                        } else if item.isAnimated {
                            Text("GIF")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9).padding(.vertical, 5)
                                .background(.black.opacity(0.55), in: Capsule())
                        }
                        Spacer()
                    }
                    .padding(14)
                    Spacer()
                }
                .allowsHitTesting(false)
            }

            // Double-tap heart burst
            if heartBurstID == item.id {
                Image(systemName: "heart.fill")
                    .font(.system(size: 72))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.35), radius: 12)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
                    .allowsHitTesting(false)
            }

            // Minimal upward-swipe deletion overlay
            if deleteProgress > 0.14 {
                let ready = deleteProgress >= 0.78
                Label(ready ? "松手移入待删" : "上滑移入待删", systemImage: "trash")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(ready ? Color.red : Color.white.opacity(0.18), in: Capsule())
                    .allowsHitTesting(false)
            }
        }
        .contentShape(.rect(cornerRadius: 16, style: .continuous))
        .onTapGesture(count: 2) { toggleFavorite(item, showBurst: true) }
        .onTapGesture { fullPhoto = item }
        .simultaneousGesture(
            MagnifyGesture().onEnded { value in
                if value.magnification < 0.78, item.date != nil {
                    dayAnchor = item
                } else if value.magnification > 1.25 {
                    fullPhoto = item
                }
            }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("照片，\(item.day) \(item.time)")
        .accessibilityHint("左右滑动查看前后照片，向上滑动移入待删除，轻点全屏查看")
        .accessibilityIdentifier(isCurrent ? "photo.card" : "photo.neighbor")
        .accessibilityHidden(!isCurrent)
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
                        confirmBatchDelete = true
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
            // Minimal progress dots
            HStack(spacing: 5) {
                ForEach(0..<max(1, batch.count), id: \.self) { idx in
                    Capsule()
                        .fill(idx == safeIndex ? Color.white : Color.white.opacity(0.24))
                        .frame(width: idx == safeIndex ? 18 : 6, height: 5)
                        .animation(.snappy(duration: 0.22), value: safeIndex)
                }
            }
            .padding(.top, 6)

            if let item = activePhoto {
                HStack(spacing: 8) {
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
                        .foregroundStyle(.white.opacity(0.75))
                    }
                    .buttonStyle(.plain)
                    .disabled(item.date == nil)
                    .accessibilityIdentifier("photo.dayButton")

                    Spacer()

                    Text("\(safeIndex + 1) / \(batch.count)")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.75))
                        .monospacedDigit()
                        .accessibilityIdentifier("photo.counter")
                }
                .padding(.horizontal, 24)

                HStack(spacing: 28) {
                    let fav = library.favorites.contains(item.id)
                    MinimalIconButton(
                        title: fav ? "取消喜欢" : "喜欢",
                        icon: fav ? "heart.fill" : "heart",
                        onImage: true,
                        tint: fav ? .pink : .white,
                        size: 46
                    ) {
                        toggleFavorite(item, showBurst: false)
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
                        triggerSwipeDelete(item)
                    }
                    .disabled(inFlight || library.busy)
                    .accessibilityIdentifier("photo.delete")
                }
                .padding(.top, 2)

                Text("左右滑动浏览 · 上滑删除")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.35))
                    .padding(.bottom, 8)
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

    private func triggerSwipeDelete(_ item: Media) {
        guard !inFlight else { return }
        inFlight = true
        impactTrigger += 1
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            flyingOutID = item.id
        }
        Task {
            try? await Task.sleep(for: .milliseconds(210))
            let ok = await library.perform(.trash, on: item.id, inPack: activePackID)
            flyingOutID = nil
            verticalDrag = 0
            inFlight = false
            if ok {
                presentUndoToast()
            }
        }
    }

    private func toggleFavorite(_ item: Media, showBurst: Bool) {
        let nextValue = !library.favorites.contains(item.id)
        selectionTrigger += 1
        if showBurst && nextValue {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.65)) {
                heartBurstID = item.id
            }
            Task {
                try? await Task.sleep(for: .milliseconds(650))
                if heartBurstID == item.id {
                    withAnimation(.easeOut(duration: 0.2)) { heartBurstID = nil }
                }
            }
        }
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
                withAnimation(.snappy) { currentIndex = idx }
            }
        }
    }
}
