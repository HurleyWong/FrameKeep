import SwiftUI
import UIKit
import Photos

/// Native 120fps horizontal paging photo browser with direct pinch/double-tap zoom
/// and smooth upward-swipe deletion (zero SwiftUI layout thrash during gestures).
struct ZoomablePhotoPager<SummaryContent: View>: UIViewControllerRepresentable {
    let items: [Media]
    @Binding var currentIndex: Int
    @Binding var isZoomed: Bool
    let scrollTrigger: UUID
    let deleteTrigger: UUID
    let onSwipeDelete: (Media) -> Void
    let summaryContent: () -> SummaryContent

    func makeUIViewController(context: Context) -> PhotoPagerViewController<SummaryContent> {
        let controller = PhotoPagerViewController<SummaryContent>()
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
        controller.onSwipeDelete = onSwipeDelete
        return controller
    }

    func updateUIViewController(_ controller: PhotoPagerViewController<SummaryContent>, context: Context) {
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
        controller.onSwipeDelete = onSwipeDelete

        controller.apply(
            items: items,
            targetIndex: currentIndex,
            scrollTrigger: scrollTrigger,
            deleteTrigger: deleteTrigger,
            summaryRootView: summaryContent()
        )
    }
}

// MARK: - Paging View Controller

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
    private var lastLaidOutSize: CGSize = .zero
    private var isAdjustingLayout = false
    private var preheatedIDs: [String] = []

    var onIndexChanged: ((Int) -> Void)?
    var onZoomStateChanged: ((Bool) -> Void)?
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
        summaryRootView: SummaryContent
    ) {
        let oldIDs = items.map(\.id)
        let newIDs = newItems.map(\.id)
        let itemsChanged = oldIDs != newIDs
        items = newItems

        // Preheat display-sized images into RAM for the current batch
        if newIDs != preheatedIDs {
            preheatedIDs = newIDs
            let targetPixels = displayTargetSize()
            PhotoImageCache.shared.preheat(items: newItems, targetSize: targetPixels)
        }

        // Keep summary hosting controller synced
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

        // Prune removed pages immediately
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

        let explicitScroll = scrollTrigger != lastScrollTrigger
        if explicitScroll {
            lastScrollTrigger = scrollTrigger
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
            currentIndex = clampedTarget
            layoutAllPages(keepIndex: clampedTarget, animated: true)
            updateActiveAccessibility()
        } else {
            ensureVisiblePagesMounted()
            updateActiveAccessibility()
        }
    }

    private func displayTargetSize() -> CGSize {
        let scale = view.window?.screen.scale ?? 3.0
        let width = max(view.bounds.width, 393) * scale
        let height = max(view.bounds.height, 640) * scale
        let maxSide = min(1600, max(width, height))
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
            summaryView.frame = CGRect(
                x: CGFloat(summaryIdx) * pageWidth + pageSpacing / 2 + 14,
                y: 8,
                width: max(200, size.width - 28),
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
                    page.onSwipeDelete = { [weak self] deletedItem in
                        self?.onSwipeDelete?(deletedItem)
                    }
                    pagingScrollView.addSubview(page)
                    mountedPages[item.id] = page
                }
            }
        }

        // Unmount far-away pages (important when user sets batch size to 50 or 100)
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
            // Reset zoom on the page we just left
            if items.indices.contains(currentIndex) {
                mountedPages[items[currentIndex].id]?.resetZoom(animated: false)
            }
            currentIndex = clamped
            ensureVisiblePagesMounted()
            updateActiveAccessibility()
            onZoomStateChanged?(false)
            onIndexChanged?(clamped)
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === pagingScrollView else { return }
        ensureVisiblePagesMounted()
        updateActiveAccessibility()
    }
}

// MARK: - Individual 120fps Zoomable Photo Page + Upward Swipe-to-Delete

@MainActor
final class ZoomablePhotoPageView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private let zoomScrollView = UIScrollView()
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let deleteBadge = UIView()
    private let deleteLabel = UILabel()

    private var item: Media?
    private var requestID: PHImageRequestID?
    private var highResRequested = false
    private var isZoomedState = false
    private var isCurrent = false
    private var isAnimatingDeletion = false
    private var lastBoundsSize: CGSize = .zero

    private lazy var doubleTapGesture: UITapGestureRecognizer = {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        tap.numberOfTapsRequired = 2
        return tap
    }()

    private lazy var upwardPanGesture: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleUpwardPan(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        return pan
    }()

    var onZoomChanged: ((Bool) -> Void)?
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

        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.layer.cornerCurve = .continuous
        imageView.layer.cornerRadius = 14
        zoomScrollView.addSubview(imageView)

        spinner.color = .white
        spinner.hidesWhenStopped = true
        addSubview(spinner)

        // Minimal upward-swipe delete indicator pill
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
            layoutImageViewToFit()
        }
    }

    func configure(item: Media, targetSize: CGSize) {
        self.item = item
        self.highResRequested = false
        self.isAnimatingDeletion = false
        zoomScrollView.transform = .identity
        zoomScrollView.alpha = 1
        zoomScrollView.zoomScale = 1.0
        deleteBadge.alpha = 0

        cancelLoad()

        if let cached = PhotoImageCache.shared.cachedImage(for: item.id, targetSize: targetSize) {
            spinner.stopAnimating()
            imageView.image = cached
            layoutImageViewToFit()
            updateAccessibilityMetadata()
            return
        }

        imageView.image = nil
        spinner.startAnimating()
        let expectedID = item.id
        requestID = PhotoImageCache.shared.loadImage(for: item, targetSize: targetSize, contentMode: .aspectFit) { [weak self] image, _ in
            guard let self, self.item?.id == expectedID else { return }
            self.spinner.stopAnimating()
            if let image {
                self.imageView.image = image
                self.layoutImageViewToFit()
            }
        }
        updateAccessibilityMetadata()
    }

    func cancelLoad() {
        if let requestID {
            PhotoImageCache.shared.cancel(requestID)
            self.requestID = nil
        }
    }

    func setActive(_ active: Bool) {
        isCurrent = active
        updateAccessibilityMetadata()
    }

    func resetZoom(animated: Bool) {
        guard zoomScrollView.zoomScale > 1.001 else { return }
        zoomScrollView.setZoomScale(1.0, animated: animated)
        updateZoomState(false)
    }

    func animateProgrammaticDelete() {
        guard let item, !isAnimatingDeletion else { return }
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

    private func updateAccessibilityMetadata() {
        isAccessibilityElement = isCurrent
        accessibilityElementsHidden = !isCurrent
        if isCurrent, let item {
            accessibilityIdentifier = "photo.card"
            accessibilityLabel = "照片，\(item.day) \(item.time)"
            accessibilityValue = isZoomedState ? "已缩放" : "原始大小"
            accessibilityHint = "双指或双击直接缩放，左右滑动翻看，向上滑动移入待删除"
        } else {
            accessibilityIdentifier = nil
        }
    }

    private func layoutImageViewToFit() {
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

        imageView.frame = CGRect(x: 0, y: 0, width: fittedWidth, height: fittedHeight)
        zoomScrollView.contentSize = CGSize(width: fittedWidth, height: fittedHeight)
        centerImageView()
    }

    private func centerImageView() {
        let boundsSize = zoomScrollView.bounds.size
        let contentFrame = imageView.frame
        let offsetX = max(0, (boundsSize.width - contentFrame.width) * 0.5)
        let offsetY = max(0, (boundsSize.height - contentFrame.height) * 0.5)
        zoomScrollView.contentInset = UIEdgeInsets(top: offsetY, left: offsetX, bottom: offsetY, right: offsetX)
    }

    private func updateZoomState(_ zoomed: Bool) {
        imageView.layer.cornerRadius = zoomed ? 0 : 14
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
        if zoomScrollView.zoomScale > 1.05 {
            zoomScrollView.setZoomScale(1.0, animated: true)
        } else {
            let targetScale: CGFloat = 2.6
            let point = gesture.location(in: imageView)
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

    // MARK: - Upward Swipe-to-Delete Gesture

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === upwardPanGesture else { return true }
        guard !isAnimatingDeletion, zoomScrollView.zoomScale <= 1.02 else { return false }
        let velocity = upwardPanGesture.velocity(in: self)
        // Strictly upward swipe only; horizontal drags pass straight to outer UIScrollView
        return velocity.y < -60 && abs(velocity.y) > abs(velocity.x) * 1.25
    }

    @objc private func handleUpwardPan(_ gesture: UIPanGestureRecognizer) {
        guard let item, !isAnimatingDeletion else { return }
        let translation = gesture.translation(in: self)
        let velocity = gesture.velocity(in: self)

        switch gesture.state {
        case .began, .changed:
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
        imageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerImageView()
        updateZoomState(scrollView.zoomScale > 1.02)
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        updateZoomState(scale > 1.02)
    }
}
