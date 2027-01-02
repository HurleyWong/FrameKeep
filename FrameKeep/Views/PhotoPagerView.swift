import SwiftUI
import Photos
import PhotosUI
import AVFoundation

#if os(iOS)
import UIKit

/// Native 120fps horizontal paging photo browser with direct pinch/double-tap zoom,
/// inline long-press Live Photo playback, and smooth upward-swipe deletion (iOS & iPadOS).
struct ZoomablePhotoPager<SummaryContent: View>: UIViewControllerRepresentable {
    let items: [Media]
    @Binding var currentIndex: Int
    @Binding var isZoomed: Bool
    @Binding var isPlayingLive: Bool
    let scrollTrigger: UUID
    let deleteTrigger: UUID
    let livePlayTrigger: UUID
    let onSwipeDelete: (Media) -> Void
    let summaryContent: () -> SummaryContent

    func makeUIViewController(context: Context) -> PhotoPagerViewController<SummaryContent> {
        let controller = PhotoPagerViewController<SummaryContent>()
        wireCallbacks(on: controller)
        return controller
    }

    func updateUIViewController(_ controller: PhotoPagerViewController<SummaryContent>, context: Context) {
        wireCallbacks(on: controller)
        controller.apply(
            items: items,
            targetIndex: currentIndex,
            scrollTrigger: scrollTrigger,
            deleteTrigger: deleteTrigger,
            livePlayTrigger: livePlayTrigger,
            summaryRootView: summaryContent()
        )
    }

    private func wireCallbacks(on controller: PhotoPagerViewController<SummaryContent>) {
        controller.onIndexChanged = { newIndex in
            if currentIndex != newIndex {
                currentIndex = newIndex
            }
        }
        controller.onZoomStateChanged = { zoomed in
            if isZoomed != zoomed {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isZoomed = zoomed
                }
            }
        }
        controller.onLivePlaybackChanged = { playing in
            if isPlayingLive != playing {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isPlayingLive = playing
                }
            }
        }
        controller.onSwipeDelete = onSwipeDelete
    }
}

// MARK: - iOS / iPadOS Paging View Controller

@MainActor
final class PhotoPagerViewController<SummaryContent: View>: UIViewController, UIScrollViewDelegate {
    private let pageSpacing: CGFloat = 16
    private let pagingScrollView = UIScrollView()

    private var items: [Media] = []
    private var mountedPages: [String: ZoomablePhotoPageView] = [:]
    private var summaryHost: UIHostingController<SummaryContent>?

    private var currentIndex: Int = 0
    private var lastScrollTrigger = UUID()
    private var lastDeleteTrigger = UUID()
    private var lastLivePlayTrigger = UUID()
    private var lastLaidOutSize: CGSize = .zero
    private var isAdjustingLayout = false
    private var preheatedIDs: [String] = []

    var onIndexChanged: ((Int) -> Void)?
    var onZoomStateChanged: ((Bool) -> Void)?
    var onLivePlaybackChanged: ((Bool) -> Void)?
    var onSwipeDelete: ((Media) -> Void)?

    private var totalPages: Int {
        items.isEmpty ? 1 : items.count + 1
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        pagingScrollView.backgroundColor = .black
        pagingScrollView.isPagingEnabled = true
        pagingScrollView.showsHorizontalScrollIndicator = false
        pagingScrollView.showsVerticalScrollIndicator = false
        pagingScrollView.alwaysBounceHorizontal = true
        pagingScrollView.alwaysBounceVertical = false
        pagingScrollView.contentInsetAdjustmentBehavior = .never
        pagingScrollView.delegate = self
        view.addSubview(pagingScrollView)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopAllLivePlayback()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = view.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        if size != lastLaidOutSize {
            lastLaidOutSize = size
            layoutAllPages(keepIndex: currentIndex, animated: false)
        }
    }

    func apply(
        items newItems: [Media],
        targetIndex: Int,
        scrollTrigger: UUID,
        deleteTrigger: UUID,
        livePlayTrigger: UUID,
        summaryRootView: SummaryContent
    ) {
        let oldIDs = items.map(\.id)
        let newIDs = newItems.map(\.id)
        let itemsChanged = oldIDs != newIDs
        items = newItems

        if newIDs != preheatedIDs {
            preheatedIDs = newIDs
            let targetPixels = displayTargetSize()
            PhotoImageCache.shared.preheat(items: newItems, targetSize: targetPixels)
        }

        if let host = summaryHost {
            host.rootView = summaryRootView
        } else {
            let host = UIHostingController(rootView: summaryRootView)
            host.view.backgroundColor = .clear
            addChild(host)
            pagingScrollView.addSubview(host.view)
            host.didMove(toParent: self)
            summaryHost = host
        }

        let validSet = Set(newIDs)
        for (id, pageView) in mountedPages where !validSet.contains(id) {
            pageView.cancelLoad()
            pageView.removeFromSuperview()
            mountedPages.removeValue(forKey: id)
        }

        let clampedTarget = min(max(0, targetIndex), max(0, totalPages - 1))

        if deleteTrigger != lastDeleteTrigger {
            lastDeleteTrigger = deleteTrigger
            if currentIndex < items.count,
               let activePage = mountedPages[items[currentIndex].id] {
                activePage.animateProgrammaticDelete()
                return
            }
        }

        if livePlayTrigger != lastLivePlayTrigger {
            lastLivePlayTrigger = livePlayTrigger
            if currentIndex < items.count,
               let activePage = mountedPages[items[currentIndex].id] {
                activePage.toggleInlineLivePlayback()
            }
        }

        let explicitScroll = scrollTrigger != lastScrollTrigger
        if explicitScroll {
            lastScrollTrigger = scrollTrigger
            stopAllLivePlayback()
            currentIndex = clampedTarget
            layoutAllPages(keepIndex: clampedTarget, animated: true)
            updateActiveAccessibility()
            return
        }

        if itemsChanged {
            currentIndex = clampedTarget
            layoutAllPages(keepIndex: clampedTarget, animated: false)
            updateActiveAccessibility()
        } else if clampedTarget != currentIndex && !pagingScrollView.isTracking && !pagingScrollView.isDecelerating {
            stopAllLivePlayback()
            currentIndex = clampedTarget
            layoutAllPages(keepIndex: clampedTarget, animated: true)
            updateActiveAccessibility()
        } else {
            ensureVisiblePagesMounted()
            updateActiveAccessibility()
        }
    }

    private func stopAllLivePlayback() {
        for page in mountedPages.values {
            page.stopLivePlayback()
        }
        onLivePlaybackChanged?(false)
    }

    private func displayTargetSize() -> CGSize {
        let scale = view.window?.screen.scale ?? 3.0
        let width = max(view.bounds.width, 393) * scale
        let height = max(view.bounds.height, 640) * scale
        let maxSide = min(1800, max(width, height))
        return CGSize(width: maxSide, height: maxSide)
    }

    private func layoutAllPages(keepIndex: Int, animated: Bool) {
        let size = view.bounds.size
        guard size.width > 0, size.height > 0 else { return }

        isAdjustingLayout = true
        defer { isAdjustingLayout = false }

        let pageWidth = size.width + pageSpacing
        pagingScrollView.frame = CGRect(
            x: -pageSpacing / 2,
            y: 0,
            width: pageWidth,
            height: size.height
        )
        pagingScrollView.contentSize = CGSize(
            width: pageWidth * CGFloat(totalPages),
            height: size.height
        )

        ensureVisiblePagesMounted()

        for (idx, item) in items.enumerated() {
            if let pageView = mountedPages[item.id] {
                let targetFrame = CGRect(
                    x: CGFloat(idx) * pageWidth + pageSpacing / 2,
                    y: 0,
                    width: size.width,
                    height: size.height
                )
                if pageView.frame != targetFrame {
                    pageView.frame = targetFrame
                }
            }
        }

        if let summaryView = summaryHost?.view {
            let summaryIdx = items.count
            let maxCardW = min(max(200, size.width - 28), 540)
            let insetX = (size.width - maxCardW) / 2
            summaryView.frame = CGRect(
                x: CGFloat(summaryIdx) * pageWidth + pageSpacing / 2 + insetX,
                y: 8,
                width: maxCardW,
                height: max(200, size.height - 16)
            )
            summaryView.isHidden = false
            summaryView.accessibilityElementsHidden = (keepIndex != summaryIdx)
        }

        let desiredOffset = CGPoint(x: CGFloat(keepIndex) * pageWidth, y: 0)
        if abs(pagingScrollView.contentOffset.x - desiredOffset.x) > 0.5 {
            pagingScrollView.setContentOffset(desiredOffset, animated: animated)
        }
    }

    private func ensureVisiblePagesMounted() {
        let size = view.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let pageWidth = size.width + pageSpacing
        let targetPixels = displayTargetSize()

        let keepRange = max(0, currentIndex - 2)...min(max(0, items.count - 1), currentIndex + 2)
        var activeWindowIDs = Set<String>()

        if !items.isEmpty {
            for idx in keepRange where items.indices.contains(idx) {
                let item = items[idx]
                activeWindowIDs.insert(item.id)
                let frame = CGRect(
                    x: CGFloat(idx) * pageWidth + pageSpacing / 2,
                    y: 0,
                    width: size.width,
                    height: size.height
                )
                if let existing = mountedPages[item.id] {
                    if existing.frame != frame {
                        existing.frame = frame
                    }
                } else {
                    let page = ZoomablePhotoPageView(frame: frame)
                    page.configure(item: item, targetSize: targetPixels)
                    page.onZoomChanged = { [weak self] zoomed in
                        self?.onZoomStateChanged?(zoomed)
                    }
                    page.onLivePlaybackChanged = { [weak self] playing in
                        self?.onLivePlaybackChanged?(playing)
                    }
                    page.onSwipeDelete = { [weak self] deletedItem in
                        self?.onSwipeDelete?(deletedItem)
                    }
                    pagingScrollView.addSubview(page)
                    mountedPages[item.id] = page
                }
            }
        }

        for (id, pageView) in mountedPages where !activeWindowIDs.contains(id) {
            pageView.cancelLoad()
            pageView.removeFromSuperview()
            mountedPages.removeValue(forKey: id)
        }
    }

    private func updateActiveAccessibility() {
        for (idx, item) in items.enumerated() {
            mountedPages[item.id]?.setActive(idx == currentIndex)
        }
        summaryHost?.view.accessibilityElementsHidden = (currentIndex != items.count)
    }

    // MARK: - UIScrollViewDelegate

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isAdjustingLayout, scrollView === pagingScrollView else { return }
        let pageWidth = scrollView.bounds.width
        guard pageWidth > 0 else { return }
        let computed = Int(round(scrollView.contentOffset.x / pageWidth))
        let clamped = min(max(0, computed), max(0, totalPages - 1))

        if clamped != currentIndex {
            if items.indices.contains(currentIndex) {
                let previousPage = mountedPages[items[currentIndex].id]
                previousPage?.stopLivePlayback()
                previousPage?.resetZoom(animated: false)
            }
            currentIndex = clamped
            ensureVisiblePagesMounted()
            updateActiveAccessibility()
            onZoomStateChanged?(false)
            onLivePlaybackChanged?(false)
            onIndexChanged?(clamped)
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === pagingScrollView else { return }
        ensureVisiblePagesMounted()
        updateActiveAccessibility()
    }
}

// MARK: - Individual 120fps Zoomable Photo Page + Inline Long-Press Live Photo + Upward Swipe Delete

@MainActor
final class ZoomablePhotoPageView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate, PHLivePhotoViewDelegate {
    private let zoomScrollView = UIScrollView()
    private let mediaContainerView = UIView()
    private let imageView = UIImageView()
    private var livePhotoView: PHLivePhotoView?
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let deleteBadge = UIView()
    private let deleteLabel = UILabel()
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    private var item: Media?
    private var targetSize: CGSize = CGSize(width: 1400, height: 1400)
    private var requestID: PHImageRequestID?
    private var liveRequestID: PHImageRequestID?
    private var loadedLivePhoto: PHLivePhoto?
    private var highResRequested = false
    private var isZoomedState = false
    private var isLivePlaying = false
    private var pendingLivePlay = false
    private var isCurrent = false
    private var isAnimatingDeletion = false
    private var lastBoundsSize: CGSize = .zero

    private lazy var doubleTapGesture: UITapGestureRecognizer = {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        tap.numberOfTapsRequired = 2
        return tap
    }()

    private lazy var liveLongPressGesture: UILongPressGestureRecognizer = {
        let press = UILongPressGestureRecognizer(target: self, action: #selector(handleLiveLongPress(_:)))
        press.minimumPressDuration = 0.22
        press.allowableMovement = 20
        press.cancelsTouchesInView = true
        press.delegate = self
        return press
    }()

    private lazy var upwardPanGesture: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleUpwardPan(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        return pan
    }()

    var onZoomChanged: ((Bool) -> Void)?
    var onLivePlaybackChanged: ((Bool) -> Void)?
    var onSwipeDelete: ((Media) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = false

        zoomScrollView.backgroundColor = .black
        zoomScrollView.minimumZoomScale = 1.0
        zoomScrollView.maximumZoomScale = 5.0
        zoomScrollView.bouncesZoom = true
        zoomScrollView.showsHorizontalScrollIndicator = false
        zoomScrollView.showsVerticalScrollIndicator = false
        zoomScrollView.contentInsetAdjustmentBehavior = .never
        zoomScrollView.decelerationRate = .fast
        zoomScrollView.delegate = self
        addSubview(zoomScrollView)

        mediaContainerView.backgroundColor = .clear
        mediaContainerView.clipsToBounds = true
        mediaContainerView.layer.cornerCurve = .continuous
        mediaContainerView.layer.cornerRadius = 14
        zoomScrollView.addSubview(mediaContainerView)

        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        mediaContainerView.addSubview(imageView)

        spinner.color = .white
        spinner.hidesWhenStopped = true
        addSubview(spinner)

        deleteBadge.backgroundColor = UIColor.white.withAlphaComponent(0.18)
        deleteBadge.layer.cornerRadius = 19
        deleteBadge.layer.cornerCurve = .continuous
        deleteBadge.alpha = 0
        deleteBadge.isUserInteractionEnabled = false

        deleteLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        deleteLabel.textColor = .white
        deleteLabel.textAlignment = .center
        deleteBadge.addSubview(deleteLabel)
        addSubview(deleteBadge)

        zoomScrollView.addGestureRecognizer(doubleTapGesture)
        zoomScrollView.addGestureRecognizer(liveLongPressGesture)
        addGestureRecognizer(upwardPanGesture)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)

        let badgeWidth: CGFloat = 144
        let badgeHeight: CGFloat = 38
        deleteBadge.frame = CGRect(
            x: (bounds.width - badgeWidth) / 2,
            y: (bounds.height - badgeHeight) / 2,
            width: badgeWidth,
            height: badgeHeight
        )
        deleteLabel.frame = deleteBadge.bounds

        if bounds.size != lastBoundsSize && !isAnimatingDeletion {
            lastBoundsSize = bounds.size
            zoomScrollView.transform = .identity
            zoomScrollView.frame = bounds
            zoomScrollView.zoomScale = 1.0
            layoutMediaToFit()
        }
    }

    func configure(item: Media, targetSize: CGSize) {
        self.item = item
        self.targetSize = targetSize
        self.highResRequested = false
        self.isAnimatingDeletion = false
        self.loadedLivePhoto = nil
        self.pendingLivePlay = false
        stopLivePlayback()

        zoomScrollView.transform = .identity
        zoomScrollView.alpha = 1
        zoomScrollView.zoomScale = 1.0
        deleteBadge.alpha = 0

        cancelLoad()

        if let cached = PhotoImageCache.shared.cachedImage(for: item.id, targetSize: targetSize) {
            spinner.stopAnimating()
            imageView.image = cached
            layoutMediaToFit()
        } else {
            imageView.image = nil
            spinner.startAnimating()
            let expectedID = item.id
            requestID = PhotoImageCache.shared.loadImage(for: item, targetSize: targetSize, contentMode: .aspectFit) { [weak self] image, _ in
                guard let self, self.item?.id == expectedID else { return }
                self.spinner.stopAnimating()
                if let image {
                    self.imageView.image = image
                    self.layoutMediaToFit()
                }
            }
        }

        if item.isLive {
            preloadLivePhoto(for: item)
        } else {
            livePhotoView?.livePhoto = nil
            livePhotoView?.alpha = 0
        }

        updateAccessibilityMetadata()
    }

    func cancelLoad() {
        if let requestID {
            PhotoImageCache.shared.cancel(requestID)
            self.requestID = nil
        }
        if let liveRequestID {
            PhotoImageCache.shared.cancel(liveRequestID)
            self.liveRequestID = nil
        }
        pendingLivePlay = false
        stopLivePlayback()
    }

    func setActive(_ active: Bool) {
        isCurrent = active
        if !active {
            pendingLivePlay = false
            stopLivePlayback()
        } else if let item, item.isLive, loadedLivePhoto == nil, liveRequestID == nil {
            preloadLivePhoto(for: item)
        }
        updateAccessibilityMetadata()
    }

    func resetZoom(animated: Bool) {
        guard zoomScrollView.zoomScale > 1.001 else { return }
        zoomScrollView.setZoomScale(1.0, animated: animated)
        updateZoomState(false)
    }

    func animateProgrammaticDelete() {
        guard let item, !isAnimatingDeletion else { return }
        stopLivePlayback()
        isAnimatingDeletion = true
        UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseIn]) {
            self.zoomScrollView.transform = CGAffineTransform(translationX: 0, y: -self.bounds.height)
                .scaledBy(x: 0.90, y: 0.90)
            self.zoomScrollView.alpha = 0
            self.deleteBadge.alpha = 0
        } completion: { _ in
            self.onSwipeDelete?(item)
        }
    }

    // MARK: - Inline Live Photo Preloading & Playback

    private func ensureLivePhotoView() -> PHLivePhotoView {
        if let existing = livePhotoView {
            existing.frame = mediaContainerView.bounds
            return existing
        }
        let view = PHLivePhotoView(frame: mediaContainerView.bounds)
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.contentMode = .scaleAspectFit
        view.isMuted = false
        view.isUserInteractionEnabled = false
        view.playbackGestureRecognizer.isEnabled = false
        view.delegate = self
        view.alpha = 0
        mediaContainerView.addSubview(view)
        livePhotoView = view
        return view
    }

    private func preloadLivePhoto(for item: Media) {
        guard item.isLive, item.asset != nil else { return }
        if let cached = PhotoImageCache.shared.cachedLivePhoto(for: item.id) {
            applyLoadedLivePhoto(cached, for: item.id)
            return
        }
        if let liveRequestID {
            PhotoImageCache.shared.cancel(liveRequestID)
            self.liveRequestID = nil
        }
        let expectedID = item.id
        liveRequestID = PhotoImageCache.shared.loadLivePhoto(for: item, targetSize: targetSize) { [weak self] livePhoto in
            guard let self, self.item?.id == expectedID else { return }
            self.liveRequestID = nil
            if let livePhoto {
                self.applyLoadedLivePhoto(livePhoto, for: expectedID)
            } else {
                self.pendingLivePlay = false
                if self.imageView.image != nil { self.spinner.stopAnimating() }
            }
        }
    }

    private func applyLoadedLivePhoto(_ livePhoto: PHLivePhoto, for id: String) {
        guard item?.id == id else { return }
        loadedLivePhoto = livePhoto
        let lpView = ensureLivePhotoView()
        lpView.livePhoto = livePhoto
        lpView.layoutIfNeeded()
        if pendingLivePlay && isCurrent && !isAnimatingDeletion {
            pendingLivePlay = false
            spinner.stopAnimating()
            beginInlineLivePlayback()
        }
    }

    func toggleInlineLivePlayback() {
        guard let item, item.isLive else { return }
        if isLivePlaying || pendingLivePlay {
            pendingLivePlay = false
            spinner.stopAnimating()
            stopLivePlayback()
        } else {
            haptic.impactOccurred()
            if loadedLivePhoto != nil {
                beginInlineLivePlayback()
            } else {
                pendingLivePlay = true
                spinner.startAnimating()
                preloadLivePhoto(for: item)
            }
        }
    }

    private func beginInlineLivePlayback() {
        guard let livePhoto = loadedLivePhoto else { return }
        configureLiveAudioSession()
        let lpView = ensureLivePhotoView()
        if lpView.livePhoto !== livePhoto {
            lpView.livePhoto = livePhoto
        }
        lpView.frame = mediaContainerView.bounds
        lpView.layoutIfNeeded()
        UIView.animate(withDuration: 0.12) {
            lpView.alpha = 1
        }
        lpView.startPlayback(with: .full)
        if !isLivePlaying {
            isLivePlaying = true
            onLivePlaybackChanged?(true)
        }
    }

    func stopLivePlayback() {
        pendingLivePlay = false
        if imageView.image != nil {
            spinner.stopAnimating()
        }
        if let lpView = livePhotoView {
            lpView.stopPlayback()
            UIView.animate(withDuration: 0.14) {
                lpView.alpha = 0
            }
        }
        if isLivePlaying {
            isLivePlaying = false
            onLivePlaybackChanged?(false)
        }
    }

    private func configureLiveAudioSession() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    @objc private func handleLiveLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard let item, item.isLive, !isAnimatingDeletion else { return }
        switch gesture.state {
        case .began:
            haptic.prepare()
            haptic.impactOccurred()
            if loadedLivePhoto != nil {
                beginInlineLivePlayback()
            } else {
                pendingLivePlay = true
                spinner.startAnimating()
                preloadLivePhoto(for: item)
            }
        case .ended, .cancelled, .failed:
            stopLivePlayback()
        default:
            break
        }
    }

    // MARK: - PHLivePhotoViewDelegate

    nonisolated func livePhotoView(_ livePhotoView: PHLivePhotoView, willBeginPlaybackWith playbackStyle: PHLivePhotoViewPlaybackStyle) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            UIView.animate(withDuration: 0.12) {
                self.livePhotoView?.alpha = 1
            }
            if !self.isLivePlaying {
                self.isLivePlaying = true
                self.onLivePlaybackChanged?(true)
            }
        }
    }

    nonisolated func livePhotoView(_ livePhotoView: PHLivePhotoView, didEndPlaybackWith playbackStyle: PHLivePhotoViewPlaybackStyle) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            UIView.animate(withDuration: 0.16) {
                self.livePhotoView?.alpha = 0
            }
            if self.isLivePlaying {
                self.isLivePlaying = false
                self.onLivePlaybackChanged?(false)
            }
        }
    }

    // MARK: - Layout & Zoom

    private func updateAccessibilityMetadata() {
        isAccessibilityElement = isCurrent
        accessibilityElementsHidden = !isCurrent
        if isCurrent, let item {
            accessibilityIdentifier = "photo.card"
            accessibilityLabel = "\(item.isLive ? "实况照片" : "照片")，\(item.day) \(item.time)"
            accessibilityValue = isZoomedState ? "已缩放" : "原始大小"
            accessibilityHint = item.isLive
                ? "长按播放实况，双指或双击直接缩放，左右滑动翻看，向上滑动移入待删除"
                : "双指或双击直接缩放，左右滑动翻看，向上滑动移入待删除"
        } else {
            accessibilityIdentifier = nil
        }
    }

    private func layoutMediaToFit() {
        let containerSize = zoomScrollView.bounds.size
        guard containerSize.width > 0, containerSize.height > 0 else { return }

        let insetWidth = max(1, containerSize.width - 20)
        let insetHeight = max(1, containerSize.height - 8)

        let imageSize: CGSize = {
            if let img = imageView.image, img.size.width > 0, img.size.height > 0 {
                return img.size
            }
            if let ratio = item?.aspectRatio, ratio > 0 {
                return CGSize(width: 1000 * ratio, height: 1000)
            }
            return CGSize(width: 3, height: 4)
        }()

        let widthRatio = insetWidth / imageSize.width
        let heightRatio = insetHeight / imageSize.height
        let scale = min(widthRatio, heightRatio)

        let fittedWidth = floor(imageSize.width * scale)
        let fittedHeight = floor(imageSize.height * scale)

        mediaContainerView.frame = CGRect(x: 0, y: 0, width: fittedWidth, height: fittedHeight)
        imageView.frame = mediaContainerView.bounds
        livePhotoView?.frame = mediaContainerView.bounds
        zoomScrollView.contentSize = CGSize(width: fittedWidth, height: fittedHeight)
        centerMediaView()
    }

    private func centerMediaView() {
        let boundsSize = zoomScrollView.bounds.size
        let contentFrame = mediaContainerView.frame
        let offsetX = max(0, (boundsSize.width - contentFrame.width) * 0.5)
        let offsetY = max(0, (boundsSize.height - contentFrame.height) * 0.5)
        zoomScrollView.contentInset = UIEdgeInsets(top: offsetY, left: offsetX, bottom: offsetY, right: offsetX)
    }

    private func updateZoomState(_ zoomed: Bool) {
        mediaContainerView.layer.cornerRadius = zoomed ? 0 : 14
        if isZoomedState != zoomed {
            isZoomedState = zoomed
            updateAccessibilityMetadata()
            onZoomChanged?(zoomed)
        }
        if zoomed && zoomScrollView.zoomScale > 1.75 && !highResRequested, let item {
            highResRequested = true
            let highResSize = CGSize(width: 2800, height: 2800)
            let expectedID = item.id
            PhotoImageCache.shared.loadImage(for: item, targetSize: highResSize, contentMode: .aspectFit) { [weak self] img, isDegraded in
                guard let self, self.item?.id == expectedID, let img, !isDegraded else { return }
                self.imageView.image = img
            }
        }
    }

    // MARK: - Double-Tap Direct Zoom

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        stopLivePlayback()
        if zoomScrollView.zoomScale > 1.05 {
            zoomScrollView.setZoomScale(1.0, animated: true)
        } else {
            let targetScale: CGFloat = 2.6
            let point = gesture.location(in: mediaContainerView)
            let width = zoomScrollView.bounds.width / targetScale
            let height = zoomScrollView.bounds.height / targetScale
            let rect = CGRect(
                x: point.x - width / 2,
                y: point.y - height / 2,
                width: width,
                height: height
            )
            zoomScrollView.zoom(to: rect, animated: true)
        }
    }

    // MARK: - Gesture Delegates & Upward Swipe-to-Delete

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === liveLongPressGesture {
            return item?.isLive == true && !isAnimatingDeletion
        }
        guard gestureRecognizer === upwardPanGesture else { return true }
        guard !isAnimatingDeletion, !isLivePlaying, zoomScrollView.zoomScale <= 1.02 else { return false }
        let velocity = upwardPanGesture.velocity(in: self)
        return velocity.y < -60 && abs(velocity.y) > abs(velocity.x) * 1.25
    }

    @objc private func handleUpwardPan(_ gesture: UIPanGestureRecognizer) {
        guard let item, !isAnimatingDeletion else { return }
        let translation = gesture.translation(in: self)
        let velocity = gesture.velocity(in: self)

        switch gesture.state {
        case .began, .changed:
            stopLivePlayback()
            let dy = min(0, translation.y)
            let progress = min(1, max(0, -dy / 115))
            let scale = 1 - progress * 0.07
            zoomScrollView.transform = CGAffineTransform(translationX: 0, y: dy).scaledBy(x: scale, y: scale)
            zoomScrollView.alpha = 1 - progress * 0.28

            if progress > 0.14 {
                let ready = progress >= 0.78
                deleteBadge.alpha = min(1, (progress - 0.14) / 0.35)
                deleteBadge.backgroundColor = ready ? .systemRed : UIColor.white.withAlphaComponent(0.20)
                deleteLabel.text = ready ? "松手移入待删" : "上滑移入待删"
            } else {
                deleteBadge.alpha = 0
            }

        case .ended, .cancelled, .failed:
            let dy = min(0, translation.y)
            let shouldDelete = gesture.state == .ended && (-dy >= 88 || -velocity.y >= 620)
            if shouldDelete {
                isAnimatingDeletion = true
                UIView.animate(withDuration: 0.20, delay: 0, options: [.curveEaseIn]) {
                    self.zoomScrollView.transform = CGAffineTransform(translationX: 0, y: -self.bounds.height)
                        .scaledBy(x: 0.90, y: 0.90)
                    self.zoomScrollView.alpha = 0
                    self.deleteBadge.alpha = 0
                } completion: { _ in
                    self.onSwipeDelete?(item)
                }
            } else {
                UIView.animate(
                    withDuration: 0.32,
                    delay: 0,
                    usingSpringWithDamping: 0.82,
                    initialSpringVelocity: 0.4
                ) {
                    self.zoomScrollView.transform = .identity
                    self.zoomScrollView.alpha = 1
                    self.deleteBadge.alpha = 0
                }
            }
        default:
            break
        }
    }

    // MARK: - UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        mediaContainerView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerMediaView()
        updateZoomState(scrollView.zoomScale > 1.02)
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        updateZoomState(scale > 1.02)
    }
}

#else
// MARK: - Native macOS Zoomable Photo Browser + Inline Live Photo Playback

import AppKit

struct ZoomablePhotoPager<SummaryContent: View>: View {
    let items: [Media]
    @Binding var currentIndex: Int
    @Binding var isZoomed: Bool
    @Binding var isPlayingLive: Bool
    let scrollTrigger: UUID
    let deleteTrigger: UUID
    let livePlayTrigger: UUID
    let onSwipeDelete: (Media) -> Void
    let summaryContent: () -> SummaryContent

    @State private var zoomScale: CGFloat = 1.0
    @GestureState private var magnifyDelta: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @GestureState private var panDelta: CGSize = .zero
    @State private var swipeUpOffset: CGFloat = 0
    @State private var flyingOut = false
    @State private var loadedLivePhoto: PHLivePhoto?
    @State private var liveRequestID: PHImageRequestID?
    @State private var hoveringCanvas = false
    @State private var lastDeleteTrigger = UUID()
    @State private var lastLivePlayTrigger = UUID()

    private var totalPages: Int {
        items.isEmpty ? 1 : items.count + 1
    }

    private var safeIndex: Int {
        min(max(0, currentIndex), max(0, totalPages - 1))
    }

    private var activePhoto: Media? {
        safeIndex < items.count ? items[safeIndex] : nil
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black

                if let item = activePhoto {
                    let effectiveZoom = max(1.0, min(5.0, zoomScale * magnifyDelta))
                    let deleteProgress = min(1.0, max(0.0, -swipeUpOffset / 110))

                    ZStack {
                        Picture(item: item, pixels: effectiveZoom > 1.6 ? 2800 : 1800, fit: true, cornerRadius: effectiveZoom > 1.02 ? 0 : 14, darkPlaceholder: true)
                            .frame(width: max(200, geo.size.width - (effectiveZoom > 1.02 ? 0 : 96)),
                                   height: max(200, geo.size.height - (effectiveZoom > 1.02 ? 0 : 16)))

                        if item.isLive, let livePhoto = loadedLivePhoto {
                            MacInlineLivePhotoView(
                                livePhoto: livePhoto,
                                isPlaying: $isPlayingLive
                            )
                            .frame(width: max(200, geo.size.width - (effectiveZoom > 1.02 ? 0 : 96)),
                                   height: max(200, geo.size.height - (effectiveZoom > 1.02 ? 0 : 16)))
                            .opacity(isPlayingLive ? 1 : 0)
                            .animation(.easeInOut(duration: 0.14), value: isPlayingLive)
                            .allowsHitTesting(false)
                        }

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
                    .scaleEffect(effectiveZoom * (1 - deleteProgress * 0.07))
                    .offset(
                        x: effectiveZoom > 1.02 ? (panOffset.width + panDelta.width) : 0,
                        y: (effectiveZoom > 1.02 ? (panOffset.height + panDelta.height) : 0) + (flyingOut ? -geo.size.height : swipeUpOffset)
                    )
                    .opacity(flyingOut ? 0 : (1 - deleteProgress * 0.28))
                    .id(item.id)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        toggleDoubleClickZoom()
                    }
                    .onLongPressGesture(minimumDuration: 0.22, maximumDistance: 20, pressing: { pressing in
                        guard item.isLive else { return }
                        if pressing {
                            startLiveIfReady(for: item)
                        } else if isPlayingLive {
                            isPlayingLive = false
                        }
                    }, perform: {})
                    .gesture(
                        MagnifyGesture()
                            .updating($magnifyDelta) { value, state, _ in
                                state = value.magnification
                            }
                            .onEnded { value in
                                let next = max(1.0, min(5.0, zoomScale * value.magnification))
                                withAnimation(.snappy(duration: 0.2)) {
                                    zoomScale = next < 1.06 ? 1.0 : next
                                    if zoomScale == 1.0 { panOffset = .zero }
                                    isZoomed = zoomScale > 1.02
                                }
                            }
                    )
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 12)
                            .updating($panDelta) { value, state, _ in
                                if zoomScale > 1.02 {
                                    state = value.translation
                                }
                            }
                            .onChanged { value in
                                guard zoomScale <= 1.02 else { return }
                                if value.translation.height < 0 && abs(value.translation.height) > abs(value.translation.width) * 1.15 {
                                    swipeUpOffset = value.translation.height
                                }
                            }
                            .onEnded { value in
                                if zoomScale > 1.02 {
                                    panOffset.width += value.translation.width
                                    panOffset.height += value.translation.height
                                    return
                                }
                                let tx = value.translation.width
                                let ty = value.translation.height
                                if ty < -85 && abs(ty) > abs(tx) * 1.15 {
                                    triggerDeleteAnimation(item)
                                } else {
                                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                        swipeUpOffset = 0
                                    }
                                    if abs(tx) > 55 && abs(tx) > abs(ty) * 1.15 {
                                        stepPage(by: tx < 0 ? 1 : -1)
                                    }
                                }
                            }
                    )
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("photo.card")
                    .accessibilityValue(isZoomed ? "已缩放" : "原始大小")
                } else {
                    summaryContent()
                        .frame(maxWidth: 520, maxHeight: min(560, max(320, geo.size.height - 24)))
                }

                // Desktop left / right edge navigation arrows (clean hover appearance)
                if !isZoomed {
                    HStack {
                        if safeIndex > 0 {
                            Button { stepPage(by: -1) } label: {
                                Image(systemName: "chevron.left")
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 42, height: 42)
                                    .floating(Circle(), onImage: true)
                            }
                            .buttonStyle(.plain)
                            .opacity(hoveringCanvas ? 0.95 : 0.45)
                            .accessibilityLabel("上一张")
                        }
                        Spacer()
                        if safeIndex < totalPages - 1 {
                            Button { stepPage(by: 1) } label: {
                                Image(systemName: "chevron.right")
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 42, height: 42)
                                    .floating(Circle(), onImage: true)
                            }
                            .buttonStyle(.plain)
                            .opacity(hoveringCanvas ? 0.95 : 0.45)
                            .accessibilityLabel("下一张")
                        }
                    }
                    .padding(.horizontal, 18)
                    .animation(.easeInOut(duration: 0.16), value: hoveringCanvas)
                }

                // Subtle zoom level pill when zoomed on macOS
                if isZoomed {
                    VStack {
                        Spacer()
                        Button {
                            withAnimation(.snappy(duration: 0.22)) {
                                zoomScale = 1.0
                                panOffset = .zero
                                isZoomed = false
                            }
                        } label: {
                            Text("\(Int((zoomScale * 100).rounded()))% · 点击复原")
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .floating(Capsule(), onImage: true)
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, 16)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .onHover { hoveringCanvas = $0 }
        }
        // macOS zoom keyboard shortcuts
        .background {
            Group {
                Button("") { adjustZoom(by: 0.5) }
                    .keyboardShortcut("=", modifiers: .command)
                Button("") { adjustZoom(by: -0.5) }
                    .keyboardShortcut("-", modifiers: .command)
                Button("") {
                    withAnimation(.snappy) {
                        zoomScale = 1.0
                        panOffset = .zero
                        isZoomed = false
                    }
                }
                .keyboardShortcut("0", modifiers: .command)
            }
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .onAppear {
            PhotoImageCache.shared.preheat(items: items, targetSize: CGSize(width: 1800, height: 1800))
            preloadLiveForCurrent()
        }
        .onChange(of: items.map(\.id)) {
            PhotoImageCache.shared.preheat(items: items, targetSize: CGSize(width: 1800, height: 1800))
            resetTransientState()
            preloadLiveForCurrent()
        }
        .onChange(of: currentIndex) {
            resetTransientState()
            preloadLiveForCurrent()
        }
        .onChange(of: deleteTrigger) { _, newVal in
            guard newVal != lastDeleteTrigger, let item = activePhoto else { return }
            lastDeleteTrigger = newVal
            triggerDeleteAnimation(item)
        }
        .onChange(of: livePlayTrigger) { _, newVal in
            guard newVal != lastLivePlayTrigger, let item = activePhoto, item.isLive else { return }
            lastLivePlayTrigger = newVal
            if isPlayingLive {
                isPlayingLive = false
            } else {
                startLiveIfReady(for: item)
            }
        }
        .onDisappear {
            if let liveRequestID { PhotoImageCache.shared.cancel(liveRequestID) }
            isPlayingLive = false
        }
    }

    private func stepPage(by delta: Int) {
        let next = min(max(0, safeIndex + delta), max(0, totalPages - 1))
        if next != currentIndex {
            withAnimation(.snappy(duration: 0.22)) {
                currentIndex = next
            }
        }
    }

    private func toggleDoubleClickZoom() {
        withAnimation(.snappy(duration: 0.22)) {
            if zoomScale > 1.05 {
                zoomScale = 1.0
                panOffset = .zero
                isZoomed = false
            } else {
                zoomScale = 2.5
                isZoomed = true
            }
        }
    }

    private func adjustZoom(by delta: CGFloat) {
        withAnimation(.snappy(duration: 0.18)) {
            let next = max(1.0, min(5.0, zoomScale + delta))
            zoomScale = next < 1.05 ? 1.0 : next
            if zoomScale == 1.0 { panOffset = .zero }
            isZoomed = zoomScale > 1.02
        }
    }

    private func triggerDeleteAnimation(_ item: Media) {
        isPlayingLive = false
        withAnimation(.easeIn(duration: 0.2)) {
            flyingOut = true
        }
        Task {
            try? await Task.sleep(for: .milliseconds(210))
            onSwipeDelete(item)
            flyingOut = false
            swipeUpOffset = 0
        }
    }

    private func resetTransientState() {
        zoomScale = 1.0
        panOffset = .zero
        swipeUpOffset = 0
        flyingOut = false
        isZoomed = false
        isPlayingLive = false
    }

    private func preloadLiveForCurrent() {
        if let liveRequestID {
            PhotoImageCache.shared.cancel(liveRequestID)
            self.liveRequestID = nil
        }
        loadedLivePhoto = nil
        guard let item = activePhoto, item.isLive else { return }
        if let cached = PhotoImageCache.shared.cachedLivePhoto(for: item.id) {
            loadedLivePhoto = cached
            return
        }
        let expectedID = item.id
        liveRequestID = PhotoImageCache.shared.loadLivePhoto(for: item, targetSize: CGSize(width: 1800, height: 1800)) { live in
            guard activePhoto?.id == expectedID else { return }
            loadedLivePhoto = live
        }
    }

    private func startLiveIfReady(for item: Media) {
        if loadedLivePhoto != nil {
            isPlayingLive = true
        } else {
            let expectedID = item.id
            liveRequestID = PhotoImageCache.shared.loadLivePhoto(for: item, targetSize: CGSize(width: 1800, height: 1800)) { live in
                guard activePhoto?.id == expectedID, let live else { return }
                loadedLivePhoto = live
                isPlayingLive = true
            }
        }
    }
}

private struct MacInlineLivePhotoView: NSViewRepresentable {
    let livePhoto: PHLivePhoto
    @Binding var isPlaying: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(isPlaying: $isPlaying)
    }

    func makeNSView(context: Context) -> PHLivePhotoView {
        let view = PHLivePhotoView()
        view.contentMode = .aspectFit
        view.isMuted = false
        view.livePhoto = livePhoto
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ nsView: PHLivePhotoView, context: Context) {
        if nsView.livePhoto !== livePhoto {
            nsView.livePhoto = livePhoto
        }
        if isPlaying && !context.coordinator.currentlyPlaying {
            context.coordinator.currentlyPlaying = true
            nsView.startPlayback(with: .full)
        } else if !isPlaying && context.coordinator.currentlyPlaying {
            context.coordinator.currentlyPlaying = false
            nsView.stopPlayback()
        }
    }

    final class Coordinator: NSObject, PHLivePhotoViewDelegate {
        @Binding var isPlaying: Bool
        var currentlyPlaying = false

        init(isPlaying: Binding<Bool>) {
            _isPlaying = isPlaying
        }

        nonisolated func livePhotoView(_ livePhotoView: PHLivePhotoView, willBeginPlaybackWith playbackStyle: PHLivePhotoViewPlaybackStyle) {
            Task { @MainActor in
                currentlyPlaying = true
                if !isPlaying { isPlaying = true }
            }
        }

        nonisolated func livePhotoView(_ livePhotoView: PHLivePhotoView, didEndPlaybackWith playbackStyle: PHLivePhotoViewPlaybackStyle) {
            Task { @MainActor in
                currentlyPlaying = false
                if isPlaying { isPlaying = false }
            }
        }
    }
}
#endif
