import SwiftUI

struct PhotoHomeView: View {
    @Environment(Library.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var focusedIndex = 1
    @State private var dragOffset: CGFloat = 0
    @State private var selectedPackID: UUID?
    @State private var showTrashSheet = false
    @State private var showBatchSizeSheet = false
    @State private var selectionTrigger = 0

    var body: some View {
        let packs = library.photoPacks
        let safeFocus = packs.isEmpty ? 0 : min(focusedIndex, packs.count - 1)

        ZStack {
            #if os(macOS)
            if let packID = selectedPackID {
                PhotoBatchView(
                    initialPackID: packID,
                    onClose: {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            selectedPackID = nil
                        }
                    }
                )
                .transition(.opacity)
            } else {
                homeContent(packs: packs, safeFocus: safeFocus)
                    .transition(.opacity)
            }
            #else
            homeContent(packs: packs, safeFocus: safeFocus)
            #endif
        }
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .darkTabBarChrome()
        .sensoryFeedback(.selection, trigger: selectionTrigger)
        .onAppear {
            focusedIndex = packs.count == 3 ? 1 : 0
            preheatCovers(packs: packs)
        }
        .onChange(of: library.packsToken) {
            dragOffset = 0
            focusedIndex = library.photoPacks.count == 3 ? 1 : 0
            preheatCovers(packs: library.photoPacks)
        }
        .onChange(of: packs.count) { _, newCount in
            if newCount == 0 {
                focusedIndex = 0
            } else if focusedIndex >= newCount {
                focusedIndex = newCount - 1
            }
        }
        #if os(iOS)
        .fullScreenCover(
            isPresented: Binding(
                get: { selectedPackID != nil },
                set: { if !$0 { selectedPackID = nil } }
            )
        ) {
            if let packID = selectedPackID {
                PhotoBatchView(
                    initialPackID: packID,
                    onClose: { selectedPackID = nil }
                )
                .preferredColorScheme(.dark)
                .modifier(FailureAlert())
            }
        }
        #endif
        .sheet(isPresented: $showTrashSheet) {
            TrashSheetView().modifier(FailureAlert())
        }
        .sheet(isPresented: $showBatchSizeSheet) {
            BatchSizeSheet()
                .preferredColorScheme(.dark)
        }
    }

    private func homeContent(packs: [PhotoAlbumPack], safeFocus: Int) -> some View {
        VStack(spacing: 0) {
            topBar

            if packs.isEmpty {
                emptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                fanCarousel(packs: packs, safeFocus: safeFocus)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                bottomIndicator(packs: packs, safeFocus: safeFocus)
            }
        }
        // Keyboard navigation for iPad Magic Keyboard & macOS
        .background {
            Group {
                Button("") { moveFocus(by: -1, count: packs.count) }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                Button("") { moveFocus(by: 1, count: packs.count) }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                Button("") {
                    if packs.indices.contains(safeFocus) {
                        openPack(packs[safeFocus].id)
                    }
                }
                .keyboardShortcut(.return, modifiers: [])
            }
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func moveFocus(by delta: Int, count: Int) {
        guard count > 0 else { return }
        let next = min(max(0, focusedIndex + delta), count - 1)
        if next != focusedIndex {
            selectionTrigger += 1
            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                focusedIndex = next
            }
        }
    }

    private func openPack(_ id: UUID) {
        selectionTrigger += 1
        #if os(macOS)
        withAnimation(.easeInOut(duration: 0.2)) {
            selectedPackID = id
        }
        #else
        selectedPackID = id
        #endif
    }

    // MARK: - Minimal Top Bar

    private var topBar: some View {
        @Bindable var library = library
        return HStack(spacing: 10) {
            Menu {
                Section("整理顺序") {
                    Picker("整理顺序", selection: $library.photoSort) {
                        ForEach(PhotoSortOrder.allCases) { order in
                            Label(order.rawValue, systemImage: order.symbol).tag(order)
                        }
                    }
                }
                Section("照片范围") {
                    Picker("照片范围", selection: $library.photoFilter) {
                        ForEach(PhotoFilter.allCases) { filter in
                            Label(filter.rawValue, systemImage: filter.symbol).tag(filter)
                        }
                    }
                }
                Section {
                    Button {
                        showBatchSizeSheet = true
                    } label: {
                        Label("调整每组数量（\(library.batchSize) 张）", systemImage: "slider.horizontal.3")
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: library.photoSort.symbol)
                        .font(.footnote.weight(.semibold))
                    Text(library.photoSort.rawValue)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    if library.photoFilter != .all {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: 6)
                    }
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .opacity(0.68)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 13)
                .frame(height: 36)
                .floating(Capsule(), onImage: true)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .tint(.white)
            .accessibilityIdentifier("photo.sortMenu")

            if library.demo {
                Text("演示")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.65))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.white.opacity(0.12), in: Capsule())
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

            Button {
                selectionTrigger += 1
                withAnimation(.spring(response: 0.42, dampingFraction: 0.84)) {
                    library.generatePhotoPacks(allowRevisit: library.unreviewedPhotoCount == 0)
                }
            } label: {
                Image(systemName: "arrow.trianglehead.2.clockwise")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .floating(Circle(), onImage: true)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("photo.shufflePacks")
            .accessibilityLabel("换三组相册")
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    // MARK: - Responsive QuLiu 3-Card Fan Carousel (iPhone + Wide iPadOS & macOS)

    private func fanCarousel(packs: [PhotoAlbumPack], safeFocus: Int) -> some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let isWide = w >= 680

            // On iPad & macOS wide displays, show all 3 full cards cleanly side by side in a studio fan
            let cardW: CGFloat = isWide
                ? min(w * 0.31, h * 0.54, 320)
                : min(w * 0.72, h * 0.58, 320)
            let cardH: CGFloat = isWide
                ? min(h * 0.76, cardW * 1.36)
                : min(h * 0.80, cardW * 1.42)
            let step: CGFloat = isWide ? cardW * 0.96 : cardW * 0.88
            let tiltDegrees: Double = isWide ? 5.5 : 7.5
            let fractionalOffset = dragOffset / max(1, step)

            ZStack {
                ForEach(Array(packs.enumerated()), id: \.element.id) { idx, pack in
                    let photos = library.items(in: pack.id)
                    if let cover = photos.first {
                        let relative = CGFloat(idx - safeFocus) + fractionalOffset
                        let absRel = abs(relative)
                        let scale = max(0.82, 1.0 - absRel * (isWide ? 0.11 : 0.13))
                        let angle = reduceMotion ? 0.0 : Double(relative) * tiltDegrees
                        let xOffset = relative * step
                        let yOffset = reduceMotion ? 0.0 : min(28, absRel * (isWide ? 16 : 18))
                        let cardOpacity = max(0.50, 1.0 - absRel * (isWide ? 0.24 : 0.34))
                        let isFocused = idx == safeFocus

                        AlbumFanCard(
                            cover: cover,
                            count: photos.count,
                            subtitle: pack.subtitle,
                            isFocused: isFocused || isWide,
                            showEnterArrow: isFocused,
                            width: cardW,
                            height: cardH
                        )
                        .contentShape(.rect(cornerRadius: 26, style: .continuous))
                        .onTapGesture {
                            guard abs(dragOffset) < 6 else { return }
                            if isFocused {
                                openPack(pack.id)
                            } else {
                                selectionTrigger += 1
                                withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                                    focusedIndex = idx
                                }
                            }
                        }
                        .scaleEffect(scale)
                        .rotationEffect(.degrees(angle), anchor: .bottom)
                        .offset(x: xOffset, y: yOffset)
                        .opacity(cardOpacity)
                        .zIndex(10 - Double(absRel) * 5)
                        .accessibilityElement(children: .ignore)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityIdentifier("photo.pack.\(idx)")
                        .accessibilityLabel("随机相册 \(idx + 1)，共 \(photos.count) 张照片")
                        .accessibilityValue(isFocused ? "已选中" : "未选中")
                        .accessibilityHint(isFocused ? "轻点进入整理，左右滑动切换相册" : "轻点切换到中间")
                        .accessibilityAction {
                            if isFocused {
                                openPack(pack.id)
                            } else {
                                selectionTrigger += 1
                                withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                                    focusedIndex = idx
                                }
                            }
                        }
                    }
                }
            }
            .frame(width: w, height: h)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { value in
                        let tx = value.translation.width
                        guard abs(tx) >= abs(value.translation.height) * 0.7 || abs(dragOffset) > 0 else { return }
                        let atLeftEdge = safeFocus == 0 && tx > 0
                        let atRightEdge = safeFocus == packs.count - 1 && tx < 0
                        dragOffset = (atLeftEdge || atRightEdge) ? tx * 0.25 : tx
                    }
                    .onEnded { value in
                        let tx = value.translation.width
                        let predicted = value.predictedEndTranslation.width
                        var target = safeFocus
                        if (tx < -45 || predicted < -cardW * 0.4) && safeFocus < packs.count - 1 {
                            target = safeFocus + 1
                        } else if (tx > 45 || predicted > cardW * 0.4) && safeFocus > 0 {
                            target = safeFocus - 1
                        }
                        if target != safeFocus { selectionTrigger += 1 }
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                            focusedIndex = target
                            dragOffset = 0
                        }
                    }
            )
            .animation(.spring(response: 0.42, dampingFraction: 0.84), value: library.packsToken)
        }
    }

    // MARK: - Minimal Bottom Dots & Hint

    private func bottomIndicator(packs: [PhotoAlbumPack], safeFocus: Int) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 7) {
                ForEach(0..<packs.count, id: \.self) { idx in
                    Capsule()
                        .fill(idx == safeFocus ? Color.white : Color.white.opacity(0.24))
                        .frame(width: idx == safeFocus ? 22 : 7, height: 5)
                        .animation(.snappy(duration: 0.22), value: safeFocus)
                }
            }

            HStack(spacing: 12) {
                #if os(macOS)
                Text("← → 或拖拽切换相册 · 点击进入整理")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.4))
                #else
                Text("左右切换相册 · 轻点开始整理")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.4))
                #endif

                Button {
                    selectionTrigger += 1
                    showBatchSizeSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Text("每组 \(library.batchSize) 张")
                            .monospacedDigit()
                        Image(systemName: "slider.horizontal.3")
                            .font(.caption2)
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.78))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.white.opacity(0.11), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("photo.batchSizeButton")
            }
            .padding(.bottom, 14)
        }
    }

    private func preheatCovers(packs: [PhotoAlbumPack]) {
        let covers = packs.compactMap { library.items(in: $0.id).first }
        PhotoImageCache.shared.preheat(items: covers, targetSize: CGSize(width: 1200, height: 1200))
    }

    // MARK: - Empty State

    @ViewBuilder
    private var emptyState: some View {
        if library.loading {
            ProgressView("正在读取照片…")
                .tint(.white)
                .foregroundStyle(.white.opacity(0.8))
        } else if library.allPhotos.isEmpty && !library.demo {
            ContentUnavailableView {
                Label("还没有可用的照片", systemImage: "photo.on.rectangle")
            } description: {
                Text("可在「统计」页中调整照片访问权限或刷新图库。")
            } actions: {
                Button("刷新图库") { Task { await library.reload() } }
                    .callToAction()
            }
        } else if library.photoFilter != .all {
            ContentUnavailableView {
                Label("该筛选下没有更多照片", systemImage: library.photoFilter.symbol)
            } description: {
                Text("切换为全部照片，或重新随机回顾。")
            } actions: {
                Button("显示全部照片") { library.photoFilter = .all }
                    .callToAction()
            }
        } else {
            ContentUnavailableView {
                Label("照片已全部整理完", systemImage: "checkmark.circle")
            } description: {
                Text("已累计浏览 \(library.reviewedPhotoCount) 张照片，待删除 \(library.binPhotos.count) 张。")
            } actions: {
                Button("再来三组随机回顾") {
                    library.generatePhotoPacks(allowRevisit: true)
                }
                .callToAction()
                .accessibilityIdentifier("photo.revisit")

                if !library.bin.isEmpty {
                    Button("查看待删除 (\(library.bin.count))") { showTrashSheet = true }
                }
            }
        }
    }
}

// MARK: - Hero Album Fan Card

private struct AlbumFanCard: View {
    let cover: Media
    let count: Int
    let subtitle: String?
    let isFocused: Bool
    let showEnterArrow: Bool
    let width: CGFloat
    let height: CGFloat

    private let cornerRadius: CGFloat = 26

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Picture(item: cover, pixels: 1200)
                .frame(width: width, height: height)

            if isFocused {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.62),
                        .init(color: .black.opacity(0.68), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 3) {
                        if let subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.white.opacity(0.84))
                        }
                        Text("\(count) 张照片")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                            .monospacedDigit()
                    }
                    Spacer()
                    if showEnterArrow {
                        Image(systemName: "arrow.up.right")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(.white.opacity(0.18), in: Circle())
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 18)
                .transition(.opacity)
            }
        }
        .frame(width: width, height: height)
        .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(.white.opacity(showEnterArrow ? 0.18 : 0.08), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(showEnterArrow ? 0.65 : 0.40), radius: showEnterArrow ? 26 : 14, y: 14)
    }
}
