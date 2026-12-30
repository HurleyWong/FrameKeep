import SwiftUI
import Photos
import AVFoundation

struct VideoFeedView: View {
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var scenePhase

    @State private var activeVideoID: String?
    @State private var safeInsets = EdgeInsets(top: 59, leading: 0, bottom: 84, trailing: 0)
    @State private var muted = false
    @State private var sharePayload: SharePayload?
    @State private var sharingID: String?
    @State private var showTrashSheet = false
    @State private var dayAnchor: Media?

    @State private var showUndoToast = false
    @State private var undoToastTask: Task<Void, Never>?
    @State private var impactTrigger = 0
    @State private var selectionTrigger = 0

    private var isVisibleAndActive: Bool {
        library.tab == .videos && scenePhase == .active && !showTrashSheet && sharePayload == nil && dayAnchor == nil
    }

    var body: some View {
        let videos = library.videoFeed

        ZStack {
            Color.black.ignoresSafeArea()

            if videos.isEmpty {
                emptyState
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(videos) { item in
                            let currentPage = (activeVideoID ?? videos.first?.id) == item.id
                            VideoFeedPage(
                                item: item,
                                isCurrentPage: currentPage,
                                isActive: isVisibleAndActive && currentPage,
                                muted: muted,
                                isFavorite: library.favorites.contains(item.id),
                                isSharing: sharingID == item.id,
                                safeTop: safeInsets.top,
                                safeBottom: safeInsets.bottom,
                                onLike: { toggleFavorite(item) },
                                onShare: { share(item) },
                                onDelete: { deleteVideo(item, in: videos) },
                                onTapDay: { if item.date != nil { dayAnchor = item } }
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
                    .onAppear { safeInsets = safeGeo.safeAreaInsets }
                    .onChange(of: safeGeo.safeAreaInsets) { _, new in safeInsets = new }
            }
            .allowsHitTesting(false)
        }
        .overlay(alignment: .top) {
            VStack(spacing: 10) {
                topBar
                    .padding(.top, 8)
                    .padding(.horizontal, 18)

                if showUndoToast && library.canUndo {
                    undoToast
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
        }
        .environment(\.colorScheme, .dark)
        .toolbarColorScheme(.dark, for: .tabBar)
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
        .sheet(item: $sharePayload) { ActivityShareSheet(items: $0.items) }
        .sheet(isPresented: $showTrashSheet) { TrashSheetView().modifier(FailureAlert()) }
        .sheet(item: $dayAnchor) { DaySheetView(anchor: $0) }
    }

    // MARK: - Top Overlay Bar

    private var topBar: some View {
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
            .accessibilityIdentifier("video.sortMenu")

            Spacer()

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
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)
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
    let isFavorite: Bool
    let isSharing: Bool
    let safeTop: CGFloat
    let safeBottom: CGFloat
    let onLike: () -> Void
    let onShare: () -> Void
    let onDelete: () -> Void
    let onTapDay: () -> Void

    @Environment(Library.self) private var library
    @State private var player: AVPlayer?
    @State private var requestID: PHImageRequestID?
    @State private var userPaused = false
    @State private var loadingVideo = false
    @State private var loadFailed = false
    @State private var progress: Double = 0
    @State private var fileSizeBytes: Int64?
    @State private var showHeartBurst = false
    @State private var timeObserver: Any?
    @State private var endObserver: NSObjectProtocol?

    var body: some View {
        ZStack {
            Color.black

            // Poster thumbnail underneath while AVPlayer loads
            Picture(item: item, pixels: 1200, fit: item.aspectRatio > 1.05)
                .ignoresSafeArea()

            if let player {
                ShortVideoPlayerSurface(
                    player: player,
                    fillScreen: item.aspectRatio <= 1.05
                )
                .ignoresSafeArea()
            } else if item.demoVideo {
                // Clean visual indicator in demo mode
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
                .accessibilityIdentifier("video.surface")

            // Top & bottom subtle gradient scrims for legibility
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [.black.opacity(0.45), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: max(110, safeTop + 70))

                Spacer()

                LinearGradient(
                    colors: [.clear, .black.opacity(0.68)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 220)
            }
            .allowsHitTesting(false)

            // Center state indicators (paused / loading / heart burst)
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

            // Bottom overlay: Left metadata + Right TikTok-style action rail + Hairline progress bar
            VStack(spacing: 12) {
                Spacer()

                HStack(alignment: .bottom, spacing: 16) {
                    // Bottom-left minimal info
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
                        .foregroundStyle(.white.opacity(0.82))
                    }
                    .shadow(color: .black.opacity(0.35), radius: 6, y: 2)

                    Spacer()

                    // Right-side short-video action rail: 喜欢 · 分享 · 删除
                    VStack(spacing: 20) {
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
                .padding(.horizontal, 18)

                // Ultra-thin playback progress indicator
                GeometryReader { barGeo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.24))
                        Capsule()
                            .fill(.white.opacity(0.92))
                            .frame(width: barGeo.size.width * min(1, max(0, progress)))
                    }
                }
                .frame(height: 2.5)
                .padding(.horizontal, 18)
                .padding(.bottom, max(12, safeBottom + 10))
            }
        }
        .clipped()
        .task(id: item.id) {
            fileSizeBytes = await library.loadFileSize(for: item)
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
        guard let asset = item.asset else {
            progress = 0.35
            return
        }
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
                    avPlayer.seek(to: .zero)
                    if !userPaused { avPlayer.play() }
                }

                let interval = CMTime(seconds: 0.1, preferredTimescale: 600)
                let obs = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { currentTime in
                    let total = playerItem.duration.seconds
                    let cur = currentTime.seconds
                    if total.isFinite && total > 0 && cur.isFinite {
                        progress = cur / total
                    }
                }

                self.endObserver = endToken
                self.timeObserver = obs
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
        if let obs = timeObserver, let player {
            player.removeTimeObserver(obs)
        }
        timeObserver = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        progress = 0
        loadingVideo = false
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
