import SwiftUI
import Photos
import AVFoundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct VideoFeedView: View {
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var scenePhase

    @State private var activeVideoID: String?
    #if os(macOS)
    @State private var safeInsets = EdgeInsets(top: 12, leading: 0, bottom: 16, trailing: 0)
    #else
    @State private var safeInsets = EdgeInsets(top: 59, leading: 0, bottom: 84, trailing: 0)
    #endif
    @State private var containerSize = CGSize(width: 393, height: 852)
    @State private var muted = false
    @State private var pauseToggleTrigger = UUID()
    @State private var sharePayload: SharePayload?
    @State private var sharingID: String?
    @State private var showTrashSheet = false
    @State private var dayAnchor: Media?
    @State private var locationAnchor: Media?

    @State private var showUndoToast = false
    @State private var undoToastTask: Task<Void, Never>?
    @State private var impactTrigger = 0
    @State private var selectionTrigger = 0

    private var isVisibleAndActive: Bool {
        library.tab == .videos && scenePhase == .active && !showTrashSheet && sharePayload == nil && dayAnchor == nil && locationAnchor == nil
    }

    var body: some View {
        let videos = library.videoFeed
        let activeID = activeVideoID ?? videos.first?.id
        let activeVideo = activeID.flatMap { id in videos.first { $0.id == id } }

        ZStack {
            Color.black.ignoresSafeArea()

            if videos.isEmpty {
                emptyState
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(videos) { item in
                            let currentPage = activeID == item.id
                            VideoFeedPage(
                                item: item,
                                isCurrentPage: currentPage,
                                isActive: isVisibleAndActive && currentPage,
                                muted: muted,
                                pauseToggleTrigger: pauseToggleTrigger,
                                isFavorite: library.favorites.contains(item.id),
                                isSharing: sharingID == item.id,
                                containerSize: containerSize,
                                safeTop: safeInsets.top,
                                safeBottom: safeInsets.bottom,
                                onLike: { toggleFavorite(item) },
                                onShare: { share(item) },
                                onDelete: { deleteVideo(item, in: videos) },
                                onTapDay: { if item.date != nil { dayAnchor = item } },
                                onTapLocation: { if item.location != nil { locationAnchor = item } }
                            )
                            .containerRelativeFrame([.horizontal, .vertical])
                            .id(item.id)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.paging)
                .scrollIndicators(.hidden)
                .scrollPosition(id: $activeVideoID)
                .ignoresSafeArea()
            }
        }
        .overlay {
            GeometryReader { safeGeo in
                Color.clear
                    .onAppear {
                        safeInsets = safeGeo.safeAreaInsets
                        containerSize = safeGeo.size
                    }
                    .onChange(of: safeGeo.safeAreaInsets) { _, new in safeInsets = new }
                    .onChange(of: safeGeo.size) { _, new in containerSize = new }
            }
            .allowsHitTesting(false)
        }
        .overlay(alignment: .top) {
            VStack(spacing: 10) {
                topBar(videos: videos, activeID: activeID)
                    .padding(.top, 8)
                    .padding(.horizontal, 18)

                if showUndoToast && library.canUndo {
                    undoToast
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
        }
        // Keyboard navigation for iPad Magic Keyboard & macOS
        .background {
            Group {
                Button("") { stepVideo(by: -1, in: videos, activeID: activeID) }
                    .keyboardShortcut(.upArrow, modifiers: [])
                Button("") { stepVideo(by: 1, in: videos, activeID: activeID) }
                    .keyboardShortcut(.downArrow, modifiers: [])
                Button("") { pauseToggleTrigger = UUID() }
                    .keyboardShortcut(.space, modifiers: [])
                Button("") { muted.toggle() }
                    .keyboardShortcut("m", modifiers: [])
                Button("") { if let activeVideo { toggleFavorite(activeVideo) } }
                    .keyboardShortcut("l", modifiers: [])
                Button("") { if let activeVideo { deleteVideo(activeVideo, in: videos) } }
                    .keyboardShortcut(.delete, modifiers: [])
                Button("") { if library.canUndo { undoLast() } }
                    .keyboardShortcut("z", modifiers: .command)
            }
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .environment(\.colorScheme, .dark)
        .darkTabBarChrome()
        .sensoryFeedback(.impact(weight: .medium), trigger: impactTrigger)
        .sensoryFeedback(.selection, trigger: selectionTrigger)
        .onAppear {
            configureAudioSession()
            if activeVideoID == nil {
                activeVideoID = library.videoFeed.first?.id
            }
            if let current = activeVideoID {
                library.markVideoViewed(current)
            }
        }
        .onChange(of: activeVideoID) { _, newID in
            if let newID {
                selectionTrigger += 1
                library.markVideoViewed(newID)
            }
        }
        .onChange(of: library.videoFeedIDs) { _, newIDs in
            if let current = activeVideoID, !newIDs.contains(current) {
                activeVideoID = newIDs.first
            } else if activeVideoID == nil {
                activeVideoID = newIDs.first
            }
        }
        .sharePresenter(payload: $sharePayload)
        .sheet(isPresented: $showTrashSheet) { TrashSheetView().modifier(FailureAlert()) }
        .sheet(item: $dayAnchor) { DaySheetView(anchor: $0) }
        .sheet(item: $locationAnchor) { PhotoLocationSheet(item: $0) }
    }

    private func stepVideo(by delta: Int, in videos: [Media], activeID: String?) {
        guard !videos.isEmpty else { return }
        let idx = activeID.flatMap { id in videos.firstIndex { $0.id == id } } ?? 0
        let next = min(max(0, idx + delta), videos.count - 1)
        if next != idx {
            withAnimation(.snappy(duration: 0.28)) {
                activeVideoID = videos[next].id
            }
        }
    }

    // MARK: - Top Overlay Bar

    private func topBar(videos: [Media], activeID: String?) -> some View {
        @Bindable var library = library
        return HStack(spacing: 10) {
            Menu {
                Picker("视频顺序", selection: $library.videoSort) {
                    ForEach(VideoSortOrder.allCases) { order in
                        Label(order.rawValue, systemImage: order.symbol).tag(order)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: library.videoSort.symbol)
                        .font(.footnote.weight(.semibold))
                    Text(library.videoSort.rawValue)
                        .font(.subheadline.weight(.medium))
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .opacity(0.75)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 13)
                .frame(height: 36)
                .floating(Capsule(), onImage: true)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .tint(.white)
            .accessibilityIdentifier("video.sortMenu")

            Spacer()

            #if os(macOS)
            if videos.count > 1 {
                HStack(spacing: 6) {
                    Button { stepVideo(by: -1, in: videos, activeID: activeID) } label: {
                        Image(systemName: "chevron.up")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .floating(Circle(), onImage: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("上一个视频")

                    Button { stepVideo(by: 1, in: videos, activeID: activeID) } label: {
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .floating(Circle(), onImage: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("下一个视频")
                }
            }
            #endif

            Button {
                muted.toggle()
                selectionTrigger += 1
            } label: {
                Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .floating(Circle(), onImage: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(muted ? "取消静音" : "静音")
            .accessibilityIdentifier("video.mute")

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
                    .background(.red.opacity(0.82), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("video.binBadge")
                .accessibilityLabel("待删除 \(library.bin.count) 项")
            }
        }
    }

    private var undoToast: some View {
        HStack(spacing: 12) {
            Text("已移入待删除")
                .font(.subheadline)
                .foregroundStyle(.white)
            Button("撤销") { undoLast() }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.yellow)
                .accessibilityIdentifier("video.undo")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .floating(Capsule(), onImage: true)
    }

    @ViewBuilder
    private var emptyState: some View {
        if library.loading {
            ProgressView("正在读取视频…")
                .tint(.white)
                .foregroundStyle(.white)
        } else {
            ContentUnavailableView {
                Label("暂无可浏览的视频", systemImage: "video.slash")
                    .foregroundStyle(.white)
            } description: {
                Text(library.binVideos.isEmpty ? "你的图库里目前没有视频。" : "图库中的视频已全部加入待删除清单。")
                    .foregroundStyle(.white.opacity(0.72))
            } actions: {
                if !library.bin.isEmpty {
                    Button("查看待删除 (\(library.bin.count))") { showTrashSheet = true }
                        .callToAction()
                }
            }
        }
    }

    // MARK: - Actions

    private func configureAudioSession() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
    }

    private func toggleFavorite(_ item: Media) {
        let next = !library.favorites.contains(item.id)
        selectionTrigger += 1
        Task { await library.perform(.favorite(next), on: item.id) }
    }

    private func share(_ item: Media) {
        guard sharingID == nil else { return }
        sharingID = item.id
        Task {
            let items = await PhotoService.loadShareItems(for: item)
            sharingID = nil
            if !items.isEmpty {
                sharePayload = SharePayload(items: items)
            }
        }
    }

    private func deleteVideo(_ item: Media, in videos: [Media]) {
        impactTrigger += 1
        let currentIdx = videos.firstIndex(where: { $0.id == item.id })
        let nextID: String? = {
            guard let idx = currentIdx else { return nil }
            if idx + 1 < videos.count { return videos[idx + 1].id }
            if idx - 1 >= 0 { return videos[idx - 1].id }
            return nil
        }()

        Task {
            if await library.perform(.trash, on: item.id) {
                withAnimation(.snappy) {
                    activeVideoID = nextID
                }
                presentUndoToast()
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
            if let id = await library.undo() {
                selectionTrigger += 1
                withAnimation(.snappy) { activeVideoID = id }
            }
        }
    }
}

// MARK: - Single Short-Video Page

private struct VideoFeedPage: View {
    let item: Media
    let isCurrentPage: Bool
    let isActive: Bool
    let muted: Bool
    let pauseToggleTrigger: UUID
    let isFavorite: Bool
    let isSharing: Bool
    let containerSize: CGSize
    let safeTop: CGFloat
    let safeBottom: CGFloat
    let onLike: () -> Void
    let onShare: () -> Void
    let onDelete: () -> Void
    let onTapDay: () -> Void
    let onTapLocation: () -> Void

    @Environment(Library.self) private var library
    @State private var player: AVPlayer?
    @State private var requestID: PHImageRequestID?
    @State private var userPaused = false
    @State private var loadingVideo = false
    @State private var loadFailed = false
    @State private var fileSizeBytes: Int64?
    @State private var placeName: String?
    @State private var showHeartBurst = false
    @State private var endObserver: NSObjectProtocol?

    /// Smart full-bleed fill: fills iPhone portrait screens with portrait videos,
    /// while keeping portrait videos cleanly uncropped on landscape iPads & macOS windows.
    private var shouldFillScreen: Bool {
        let containerRatio = containerSize.width / max(1, containerSize.height)
        return abs(item.aspectRatio - containerRatio) < 0.35
    }

    var body: some View {
        ZStack {
            Color.black

            Picture(item: item, pixels: 1200, fit: !shouldFillScreen)
                .ignoresSafeArea()

            if let player {
                ShortVideoPlayerSurface(
                    player: player,
                    fillScreen: shouldFillScreen
                )
                .ignoresSafeArea()
            } else if item.demoVideo {
                Color.black.opacity(0.18)
            }

            // Tap to pause/play, double-tap to like
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    triggerLikeBurst()
                }
                .onTapGesture {
                    togglePlayPause()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("视频，\(item.day)，时长 \(item.duration)")
                .accessibilityHint("轻点暂停或播放，双击喜欢，上下滑动切换视频")
                .accessibilityIdentifier(isCurrentPage ? "video.surface" : "video.surface.offscreen")
                .accessibilityHidden(!isCurrentPage)

            // Top & bottom subtle gradient scrims for legibility
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [.black.opacity(0.42), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: max(96, safeTop + 64))

                Spacer()

                LinearGradient(
                    colors: [.clear, .black.opacity(0.68)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 220)
            }
            .allowsHitTesting(false)

            // Center state indicators
            if showHeartBurst {
                Image(systemName: "heart.fill")
                    .font(.system(size: 84))
                    .foregroundStyle(.pink)
                    .shadow(color: .black.opacity(0.3), radius: 14)
                    .transition(.scale(scale: 0.45).combined(with: .opacity))
                    .allowsHitTesting(false)
            } else if userPaused {
                Image(systemName: "play.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.white.opacity(0.88))
                    .frame(width: 74, height: 74)
                    .background(.black.opacity(0.35), in: Circle())
                    .allowsHitTesting(false)
            } else if loadingVideo && player == nil && !item.demoVideo {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.1)
                    .allowsHitTesting(false)
            } else if loadFailed {
                Button {
                    loadAndPlay()
                } label: {
                    Label("点击重试加载视频", systemImage: "icloud.slash")
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .floating(Capsule(), onImage: true)
                }
            }

            // Right-side Douyin-style action rail (elevated into natural middle-lower-right thumb zone)
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    VStack(spacing: 22) {
                        railButton(
                            icon: isFavorite ? "heart.fill" : "heart",
                            label: isFavorite ? "已喜欢" : "喜欢",
                            tint: isFavorite ? .pink : .white,
                            action: onLike
                        )
                        .accessibilityIdentifier(isCurrentPage ? "video.like" : "video.like.offscreen")

                        Button(action: onShare) {
                            VStack(spacing: 5) {
                                Group {
                                    if isSharing {
                                        ProgressView().tint(.white).controlSize(.small)
                                    } else {
                                        Image(systemName: "arrowshape.turn.up.right.fill")
                                            .font(.system(size: 22, weight: .medium))
                                            .foregroundStyle(.white)
                                    }
                                }
                                .frame(width: 48, height: 48)
                                .floating(Circle(), onImage: true)

                                Text("分享")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.white)
                                    .shadow(color: .black.opacity(0.45), radius: 4)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(isSharing)
                        .accessibilityLabel("分享视频")
                        .accessibilityIdentifier(isCurrentPage ? "video.share" : "video.share.offscreen")

                        railButton(
                            icon: "trash.fill",
                            label: "删除",
                            tint: .red,
                            action: onDelete
                        )
                        .accessibilityIdentifier(isCurrentPage ? "video.delete" : "video.delete.offscreen")
                    }
                    .accessibilityHidden(!isCurrentPage)
                }
                .padding(.trailing, containerSize.width >= 680 ? 24 : 14)
                .padding(.bottom, max(120, safeBottom + 122))
            }

            // Bottom-left metadata + smooth 60fps CALayer progress bar
            VStack(spacing: 12) {
                Spacer()

                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        Button(action: onTapDay) {
                            HStack(spacing: 5) {
                                Text(item.day)
                                    .font(.headline)
                                if item.date != nil {
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .opacity(0.75)
                                }
                            }
                            .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)

                        HStack(spacing: 8) {
                            if !item.time.isEmpty {
                                Text(item.time)
                            }
                            Text("·")
                            Text(item.duration).monospacedDigit()
                            if let bytes = fileSizeBytes, bytes > 0 {
                                Text("·")
                                Text(Formatters.byteString(bytes)).monospacedDigit()
                            }
                            if item.demoVideo {
                                Text("· 演示")
                            }
                        }
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.84))

                        if item.location != nil {
                            Button(action: onTapLocation) {
                                HStack(spacing: 4) {
                                    Image(systemName: "mappin.and.ellipse")
                                        .font(.caption2.weight(.semibold))
                                    Text(placeName ?? "查看拍摄地点")
                                        .lineLimit(1)
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.semibold))
                                        .opacity(0.7)
                                }
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.82))
                                .padding(.vertical, 5)
                                .padding(.trailing, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier(isCurrentPage ? "video.locationButton" : "video.location.offscreen")
                        }
                    }
                    .shadow(color: .black.opacity(0.35), radius: 6, y: 2)

                    Spacer(minLength: 72)
                }
                .padding(.horizontal, 18)

                SmoothVideoProgressBar(
                    player: player,
                    isActive: isActive && !userPaused,
                    fallbackDuration: item.durationSeconds,
                    demoProgress: item.demoVideo ? 0.35 : nil
                )
                .frame(height: 2.5)
                .padding(.horizontal, 18)
                .padding(.bottom, max(28, safeBottom + 14))
            }
        }
        .clipped()
        .task(id: item.id) {
            fileSizeBytes = await library.loadFileSize(for: item)
            placeName = LocationResolver.shared.cachedShortName(for: item)
            if item.location != nil && placeName == nil {
                placeName = await LocationResolver.shared.resolve(for: item)?.shortName
            }
        }
        .onAppear {
            if isActive { loadAndPlay() }
        }
        .onChange(of: isActive) { _, active in
            if active {
                userPaused = false
                if let player {
                    player.isMuted = muted
                    player.play()
                } else {
                    loadAndPlay()
                }
            } else {
                teardownPlayer()
            }
        }
        .onChange(of: pauseToggleTrigger) {
            if isActive { togglePlayPause() }
        }
        .onChange(of: muted) { _, isMuted in
            player?.isMuted = isMuted
        }
        .onDisappear {
            teardownPlayer()
        }
    }

    private func railButton(icon: String, label: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 48, height: 48)
                    .floating(Circle(), onImage: true)

                Text(label)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.45), radius: 4)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func togglePlayPause() {
        guard let player else { return }
        if userPaused {
            userPaused = false
            player.play()
        } else {
            userPaused = true
            player.pause()
        }
    }

    private func triggerLikeBurst() {
        if !isFavorite {
            onLike()
        }
        withAnimation(.spring(response: 0.25, dampingFraction: 0.6)) {
            showHeartBurst = true
        }
        Task {
            try? await Task.sleep(for: .milliseconds(650))
            withAnimation(.easeOut(duration: 0.2)) { showHeartBurst = false }
        }
    }

    private func loadAndPlay() {
        guard let asset = item.asset else { return }
        teardownPlayer()
        loadingVideo = true
        loadFailed = false

        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .automatic

        requestID = PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { playerItem, _ in
            Task { @MainActor in
                loadingVideo = false
                guard isActive else { return }
                guard let playerItem else {
                    loadFailed = true
                    return
                }
                let avPlayer = AVPlayer(playerItem: playerItem)
                avPlayer.isMuted = muted
                avPlayer.actionAtItemEnd = .none

                let endToken = NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemDidPlayToEndTime,
                    object: playerItem,
                    queue: .main
                ) { _ in
                    avPlayer.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { finished in
                        if finished && !userPaused {
                            avPlayer.play()
                        }
                    }
                }

                self.endObserver = endToken
                self.player = avPlayer
                if !userPaused { avPlayer.play() }
            }
        }
    }

    private func teardownPlayer() {
        if let requestID {
            PHImageManager.default().cancelImageRequest(requestID)
            self.requestID = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        loadingVideo = false
    }
}

// MARK: - 60fps Zero-Flicker CALayer Video Progress Bar & Player Surface

#if os(iOS)
private struct SmoothVideoProgressBar: UIViewRepresentable {
    let player: AVPlayer?
    let isActive: Bool
    let fallbackDuration: TimeInterval
    let demoProgress: Double?

    func makeUIView(context: Context) -> ProgressBarView {
        let view = ProgressBarView()
        view.update(player: player, isActive: isActive, fallbackDuration: fallbackDuration, demoProgress: demoProgress)
        return view
    }

    func updateUIView(_ uiView: ProgressBarView, context: Context) {
        uiView.update(player: player, isActive: isActive, fallbackDuration: fallbackDuration, demoProgress: demoProgress)
    }

    static func dismantleUIView(_ uiView: ProgressBarView, coordinator: ()) {
        uiView.stop()
    }

    final class ProgressBarView: UIView {
        private let trackLayer = CALayer()
        private let fillLayer = CALayer()
        private weak var player: AVPlayer?
        private var displayLink: CADisplayLink?
        private var fallbackDuration: TimeInterval = 0
        private var lastValidDuration: TimeInterval = 0
        private var currentFraction: CGFloat = 0
        private var demoProgress: Double?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear

            trackLayer.backgroundColor = UIColor.white.withAlphaComponent(0.24).cgColor
            fillLayer.backgroundColor = UIColor.white.withAlphaComponent(0.92).cgColor
            layer.addSublayer(trackLayer)
            layer.addSublayer(fillLayer)
        }

        required init?(coder: NSCoder) { fatalError() }

        deinit { stop() }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let radius = bounds.height / 2
            trackLayer.frame = bounds
            trackLayer.cornerRadius = radius
            fillLayer.cornerRadius = radius
            applyFillWidth(currentFraction)
            CATransaction.commit()
        }

        func update(player: AVPlayer?, isActive: Bool, fallbackDuration: TimeInterval, demoProgress: Double?) {
            let playerChanged = self.player !== player
            self.player = player
            self.fallbackDuration = fallbackDuration
            self.demoProgress = demoProgress

            if playerChanged {
                lastValidDuration = fallbackDuration
                currentFraction = CGFloat(demoProgress ?? 0)
                applyFillWidth(currentFraction)
            }

            if let demoProgress, player == nil {
                stop()
                currentFraction = CGFloat(demoProgress)
                applyFillWidth(currentFraction)
                return
            }

            if isActive, player != nil {
                start()
            } else {
                displayLink?.isPaused = true
                if player == nil {
                    stop()
                    currentFraction = 0
                    applyFillWidth(0)
                }
            }
        }

        private func start() {
            if let displayLink {
                displayLink.isPaused = false
                return
            }
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            displayLink = link
        }

        func stop() {
            displayLink?.invalidate()
            displayLink = nil
        }

        @objc private func tick() {
            guard let player else { return }
            let itemDuration = player.currentItem?.duration.seconds ?? .nan
            if itemDuration.isFinite && itemDuration > 0.05 {
                lastValidDuration = itemDuration
            }
            let total = lastValidDuration > 0.05 ? lastValidDuration : fallbackDuration
            guard total > 0.05 else { return }

            let cur = player.currentTime().seconds
            guard cur.isFinite && cur >= 0 else { return }
            let fraction = CGFloat(min(1.0, max(0.0, cur / total)))
            currentFraction = fraction
            applyFillWidth(fraction)
        }

        private func applyFillWidth(_ fraction: CGFloat) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fillLayer.frame = CGRect(
                x: 0,
                y: 0,
                width: bounds.width * min(1, max(0, fraction)),
                height: bounds.height
            )
            CATransaction.commit()
        }
    }
}

private struct ShortVideoPlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    let fillScreen: Bool

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.backgroundColor = .black
        view.playerLayer.player = player
        view.playerLayer.videoGravity = fillScreen ? .resizeAspectFill : .resizeAspect
        return view
    }

    func updateUIView(_ uiView: PlayerLayerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        uiView.playerLayer.videoGravity = fillScreen ? .resizeAspectFill : .resizeAspect
    }

    final class PlayerLayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

#else

private struct SmoothVideoProgressBar: NSViewRepresentable {
    let player: AVPlayer?
    let isActive: Bool
    let fallbackDuration: TimeInterval
    let demoProgress: Double?

    func makeNSView(context: Context) -> MacProgressBarView {
        let view = MacProgressBarView()
        view.update(player: player, isActive: isActive, fallbackDuration: fallbackDuration, demoProgress: demoProgress)
        return view
    }

    func updateNSView(_ nsView: MacProgressBarView, context: Context) {
        nsView.update(player: player, isActive: isActive, fallbackDuration: fallbackDuration, demoProgress: demoProgress)
    }

    static func dismantleNSView(_ nsView: MacProgressBarView, coordinator: ()) {
        nsView.stop()
    }

    final class MacProgressBarView: NSView {
        private let trackLayer = CALayer()
        private let fillLayer = CALayer()
        private weak var player: AVPlayer?
        private var timer: Timer?
        private var fallbackDuration: TimeInterval = 0
        private var lastValidDuration: TimeInterval = 0
        private var currentFraction: CGFloat = 0

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.backgroundColor = NSColor.clear.cgColor
            trackLayer.backgroundColor = NSColor.white.withAlphaComponent(0.24).cgColor
            fillLayer.backgroundColor = NSColor.white.withAlphaComponent(0.92).cgColor
            layer?.addSublayer(trackLayer)
            layer?.addSublayer(fillLayer)
        }

        required init?(coder: NSCoder) { fatalError() }

        deinit { stop() }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let radius = bounds.height / 2
            trackLayer.frame = bounds
            trackLayer.cornerRadius = radius
            fillLayer.cornerRadius = radius
            applyFillWidth(currentFraction)
            CATransaction.commit()
        }

        func update(player: AVPlayer?, isActive: Bool, fallbackDuration: TimeInterval, demoProgress: Double?) {
            let playerChanged = self.player !== player
            self.player = player
            self.fallbackDuration = fallbackDuration

            if playerChanged {
                lastValidDuration = fallbackDuration
                currentFraction = CGFloat(demoProgress ?? 0)
                applyFillWidth(currentFraction)
            }

            if let demoProgress, player == nil {
                stop()
                currentFraction = CGFloat(demoProgress)
                applyFillWidth(currentFraction)
                return
            }

            if isActive, player != nil {
                start()
            } else {
                stop()
                if player == nil {
                    currentFraction = 0
                    applyFillWidth(0)
                }
            }
        }

        private func start() {
            guard timer == nil else { return }
            let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }

        func stop() {
            timer?.invalidate()
            timer = nil
        }

        @MainActor
        private func tick() {
            guard let player else { return }
            let itemDuration = player.currentItem?.duration.seconds ?? .nan
            if itemDuration.isFinite && itemDuration > 0.05 {
                lastValidDuration = itemDuration
            }
            let total = lastValidDuration > 0.05 ? lastValidDuration : fallbackDuration
            guard total > 0.05 else { return }
            let cur = player.currentTime().seconds
            guard cur.isFinite && cur >= 0 else { return }
            let fraction = CGFloat(min(1.0, max(0.0, cur / total)))
            currentFraction = fraction
            applyFillWidth(fraction)
        }

        private func applyFillWidth(_ fraction: CGFloat) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fillLayer.frame = CGRect(
                x: 0,
                y: 0,
                width: bounds.width * min(1, max(0, fraction)),
                height: bounds.height
            )
            CATransaction.commit()
        }
    }
}

private struct ShortVideoPlayerSurface: NSViewRepresentable {
    let player: AVPlayer
    let fillScreen: Bool

    func makeNSView(context: Context) -> MacPlayerLayerView {
        let view = MacPlayerLayerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = fillScreen ? .resizeAspectFill : .resizeAspect
        return view
    }

    func updateNSView(_ nsView: MacPlayerLayerView, context: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
        }
        nsView.playerLayer.videoGravity = fillScreen ? .resizeAspectFill : .resizeAspect
    }

    final class MacPlayerLayerView: NSView {
        let playerLayer = AVPlayerLayer()

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.cgColor
            layer?.addSublayer(playerLayer)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }
    }
}
#endif
