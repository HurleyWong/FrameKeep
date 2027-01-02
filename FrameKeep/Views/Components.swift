import SwiftUI
import PhotosUI
import AVKit
import ImageIO
import QuartzCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Cross-platform decoded animated image sequence (GIF, animated WebP, APNG, HEICS)
/// preserving exact per-frame delays for smooth CoreAnimation playback on iOS, iPadOS, and macOS.
final class AnimatedSequence: @unchecked Sendable {
    let frames: [CGImage]
    let keyTimes: [NSNumber]
    let duration: Double
    let byteCost: Int

    init(frames: [CGImage], keyTimes: [NSNumber], duration: Double) {
        self.frames = frames
        self.keyTimes = keyTimes
        self.duration = max(0.1, duration)
        self.byteCost = frames.reduce(0) { $0 + $1.bytesPerRow * $1.height }
    }

    var firstFrame: CGImage? { frames.first }

    func makeKeyframeAnimation() -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: "contents")
        animation.calculationMode = .discrete
        if let last = frames.last {
            animation.values = frames + [last]
            animation.keyTimes = keyTimes + [NSNumber(value: 1.0)]
        } else {
            animation.values = frames
            animation.keyTimes = keyTimes
        }
        animation.duration = duration
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        return animation
    }

    static func decode(from data: Data, maxFrames: Int = 180) -> AnimatedSequence? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count >= 2 else { return nil }

        // Uniformly subsample very long GIFs while preserving true total playback duration.
        let strideStep = max(1, Int(ceil(Double(count) / Double(maxFrames))))
        let targetCount = max(2, (count + strideStep - 1) / strideStep)
        let maxSide = min(960, max(320, Int(sqrt(22_000_000.0 / Double(targetCount)))))
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide
        ] as CFDictionary

        var frames: [CGImage] = []
        var delays: [Double] = []
        frames.reserveCapacity(targetCount)
        delays.reserveCapacity(targetCount)

        var idx = 0
        while idx < count {
            var bucketDelay = 0.0
            let bucketEnd = min(count, idx + strideStep)
            for j in idx..<bucketEnd {
                bucketDelay += frameDelay(at: j, source: source)
            }
            if let cgFrame = CGImageSourceCreateThumbnailAtIndex(source, idx, options) {
                frames.append(cgFrame)
                delays.append(max(0.02, bucketDelay))
            }
            idx = bucketEnd
        }

        guard frames.count >= 2 else { return nil }
        let totalDuration = max(0.1, delays.reduce(0, +))
        var keyTimes: [NSNumber] = []
        keyTimes.reserveCapacity(frames.count)
        var elapsed = 0.0
        for d in delays {
            keyTimes.append(NSNumber(value: min(0.9999, elapsed / totalDuration)))
            elapsed += d
        }
        return AnimatedSequence(frames: frames, keyTimes: keyTimes, duration: totalDuration)
    }

    static func makeDemoSequence(from image: PlatformImage) -> AnimatedSequence? {
        #if os(macOS)
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        #else
        guard let cg = image.cgImage else { return nil }
        #endif
        let w = CGFloat(cg.width)
        let h = CGFloat(cg.height)
        guard w > 40, h > 40 else { return nil }

        let zoomSteps: [CGFloat] = [1.0, 1.015, 1.03, 1.045, 1.06, 1.075, 1.06, 1.045, 1.03, 1.015]
        var frames: [CGImage] = []
        for zoom in zoomSteps {
            let cw = w / zoom
            let ch = h / zoom
            let rect = CGRect(x: (w - cw) / 2, y: (h - ch) / 2, width: cw, height: ch).integral
            if let cropped = cg.cropping(to: rect) {
                frames.append(cropped)
            }
        }
        guard frames.count >= 2 else { return nil }
        let count = frames.count
        let keyTimes = (0..<count).map { NSNumber(value: Double($0) / Double(count)) }
        return AnimatedSequence(frames: frames, keyTimes: keyTimes, duration: Double(count) * 0.11)
    }

    private static func frameDelay(at index: Int, source: CGImageSource) -> Double {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] else {
            return 0.1
        }
        let dictionaries: [(CFString, CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSUnclampedDelayTime, kCGImagePropertyHEICSDelayTime)
        ]
        for (dictKey, unclampedKey, clampedKey) in dictionaries {
            if let dict = props[dictKey] as? [CFString: Any] {
                if let unclamped = dict[unclampedKey] as? Double, unclamped > 0.01 {
                    return unclamped
                }
                if let clamped = dict[clampedKey] as? Double, clamped > 0.01 {
                    return clamped
                }
            }
        }
        return 0.1
    }
}

@MainActor
final class PhotoImageCache {
    static let shared = PhotoImageCache()

    private let cache = NSCache<NSString, PlatformImage>()
    private let liveCache = NSCache<NSString, PHLivePhoto>()
    private let animatedCache = NSCache<NSString, AnimatedSequence>()
    private let manager = PHCachingImageManager()

    private init() {
        cache.countLimit = 80
        cache.totalCostLimit = 220 * 1024 * 1024
        liveCache.countLimit = 12
        animatedCache.countLimit = 10
        animatedCache.totalCostLimit = 140 * 1024 * 1024
        manager.allowsCachingHighQualityImages = true
    }

    private func cacheKey(id: String, bucket: Int) -> NSString {
        "\(id)#\(bucket)" as NSString
    }

    private func bucket(for targetSize: CGSize) -> Int {
        let maxSide = max(targetSize.width, targetSize.height)
        if maxSide <= 600 { return 500 }
        if maxSide <= 1800 { return 1400 }
        return 2800
    }

    func cachedImage(for id: String, targetSize: CGSize) -> PlatformImage? {
        let b = bucket(for: targetSize)
        if let exact = cache.object(forKey: cacheKey(id: id, bucket: b)) {
            return exact
        }
        if b < 1400, let med = cache.object(forKey: cacheKey(id: id, bucket: 1400)) {
            return med
        }
        if b < 2800, let high = cache.object(forKey: cacheKey(id: id, bucket: 2800)) {
            return high
        }
        return nil
    }

    func store(_ image: PlatformImage, for id: String, targetSize: CGSize) {
        let b = bucket(for: targetSize)
        cache.setObject(image, forKey: cacheKey(id: id, bucket: b), cost: image.estimatedByteCost)
    }

    func preheat(items: [Media], targetSize: CGSize) {
        let assets = items.compactMap(\.asset)
        if !assets.isEmpty {
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            options.resizeMode = .fast
            manager.startCachingImages(
                for: assets,
                targetSize: targetSize,
                contentMode: .aspectFit,
                options: options
            )
        }
        for item in items.prefix(24) {
            if cachedImage(for: item.id, targetSize: targetSize) != nil { continue }
            loadImage(for: item, targetSize: targetSize, contentMode: .aspectFit) { _, _ in }
        }
    }

    func stopPreheating(items: [Media], targetSize: CGSize) {
        let assets = items.compactMap(\.asset)
        guard !assets.isEmpty else { return }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        manager.stopCachingImages(
            for: assets,
            targetSize: targetSize,
            contentMode: .aspectFit,
            options: options
        )
    }

    @discardableResult
    func loadImage(
        for item: Media,
        targetSize: CGSize,
        contentMode: PHImageContentMode = .aspectFit,
        completion: @escaping @MainActor (PlatformImage?, Bool) -> Void
    ) -> PHImageRequestID? {
        if let hit = cachedImage(for: item.id, targetSize: targetSize) {
            completion(hit, false)
            return nil
        }
        guard let asset = item.asset else {
            let name = item.demoVideo ? "sample\(abs(item.id.hashValue) % 8).jpg" : item.id + ".jpg"
            let img = PlatformImage.bundledSample(named: name)
            if let img { store(img, for: item.id, targetSize: targetSize) }
            completion(img, false)
            return nil
        }

        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        let id = item.id

        return manager.requestImage(
            for: asset,
            targetSize: targetSize,
            contentMode: contentMode,
            options: options
        ) { [weak self] result, info in
            let cancelled = (info?[PHImageCancelledKey] as? Bool) == true
            guard !cancelled else { return }
            let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) == true
            Task { @MainActor in
                if let result {
                    if !isDegraded {
                        self?.store(result, for: id, targetSize: targetSize)
                    }
                    completion(result, isDegraded)
                } else if !isDegraded {
                    completion(nil, false)
                }
            }
        }
    }

    func cachedLivePhoto(for id: String) -> PHLivePhoto? {
        liveCache.object(forKey: id as NSString)
    }

    @discardableResult
    func loadLivePhoto(
        for item: Media,
        targetSize: CGSize,
        completion: @escaping @MainActor (PHLivePhoto?) -> Void
    ) -> PHImageRequestID? {
        if let hit = cachedLivePhoto(for: item.id) {
            completion(hit)
            return nil
        }
        guard item.isLive, let asset = item.asset else {
            completion(nil)
            return nil
        }

        let options = PHLivePhotoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        let id = item.id

        return manager.requestLivePhoto(
            for: asset,
            targetSize: targetSize,
            contentMode: .aspectFit,
            options: options
        ) { [weak self] livePhoto, info in
            let cancelled = (info?[PHImageCancelledKey] as? Bool) == true
            guard !cancelled else { return }
            let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) == true
            Task { @MainActor in
                if let livePhoto {
                    if !isDegraded {
                        self?.liveCache.setObject(livePhoto, forKey: id as NSString)
                    }
                    completion(livePhoto)
                } else if !isDegraded {
                    completion(nil)
                }
            }
        }
    }

    func cachedAnimatedSequence(for id: String) -> AnimatedSequence? {
        animatedCache.object(forKey: id as NSString)
    }

    @discardableResult
    func loadAnimatedSequence(
        for item: Media,
        completion: @escaping @MainActor (AnimatedSequence?) -> Void
    ) -> PHImageRequestID? {
        if let hit = cachedAnimatedSequence(for: item.id) {
            completion(hit)
            return nil
        }
        guard item.isAnimated else {
            completion(nil)
            return nil
        }
        guard let asset = item.asset else {
            let id = item.id
            let fallback = PlatformImage.bundledSample(named: "\(id).jpg")
            Task.detached(priority: .userInitiated) {
                let seq = fallback.flatMap { AnimatedSequence.makeDemoSequence(from: $0) }
                await MainActor.run {
                    if let seq {
                        self.animatedCache.setObject(seq, forKey: id as NSString, cost: seq.byteCost)
                    }
                    completion(seq)
                }
            }
            return nil
        }

        return requestAnimatedData(for: asset, id: item.id, version: .current, allowOriginalFallback: true, completion: completion)
    }

    private func requestAnimatedData(
        for asset: PHAsset,
        id: String,
        version: PHImageRequestOptionsVersion,
        allowOriginalFallback: Bool,
        completion: @escaping @MainActor (AnimatedSequence?) -> Void
    ) -> PHImageRequestID {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.version = version

        return manager.requestImageDataAndOrientation(for: asset, options: options) { [weak self] data, _, _, info in
            let cancelled = (info?[PHImageCancelledKey] as? Bool) == true
            guard !cancelled else { return }
            Task.detached(priority: .userInitiated) {
                let decoded = data.flatMap { AnimatedSequence.decode(from: $0) }
                await MainActor.run {
                    if let decoded {
                        self?.animatedCache.setObject(decoded, forKey: id as NSString, cost: decoded.byteCost)
                        completion(decoded)
                    } else if allowOriginalFallback && version != .original {
                        _ = self?.requestAnimatedData(
                            for: asset,
                            id: id,
                            version: .original,
                            allowOriginalFallback: false,
                            completion: completion
                        )
                    } else {
                        completion(nil)
                    }
                }
            }
        }
    }

    @discardableResult
    func loadLoopingVideoPlayerItem(
        for item: Media,
        completion: @escaping @MainActor (AVPlayerItem?) -> Void
    ) -> PHImageRequestID? {
        guard item.isLoopingVideoImage, let asset = item.asset else {
            completion(nil)
            return nil
        }
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .automatic
        return manager.requestPlayerItem(forVideo: asset, options: options) { playerItem, info in
            let cancelled = (info?[PHImageCancelledKey] as? Bool) == true
            guard !cancelled else { return }
            Task { @MainActor in
                completion(playerItem)
            }
        }
    }

    func cancel(_ requestID: PHImageRequestID) {
        manager.cancelImageRequest(requestID)
    }
}

extension View {
    @ViewBuilder
    func floating<S: Shape>(_ shape: S, onImage: Bool = false) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            if onImage {
                self.glassEffect(.regular.tint(.black.opacity(0.32)).interactive(), in: shape)
            } else {
                self.glassEffect(.regular.interactive(), in: shape)
            }
        } else if onImage {
            self.background(.white.opacity(0.12), in: shape)
                .overlay(shape.stroke(.white.opacity(0.14), lineWidth: 0.6))
        } else {
            self.background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(.primary.opacity(0.08), lineWidth: 0.6))
        }
    }

    @ViewBuilder
    func callToAction() -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            self.buttonStyle(.glassProminent).controlSize(.large)
        } else {
            self.buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule)
        }
    }

    func squarePhoto(_ radius: CGFloat = 10) -> some View {
        Color.clear.aspectRatio(1, contentMode: .fit).overlay { self }
            .clipShape(.rect(cornerRadius: radius, style: .continuous))
    }
}

struct MinimalIconButton: View {
    let title: String
    let icon: String
    var onImage = false
    var tint: Color?
    var size: CGFloat = 44
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size * 0.41, weight: .medium))
                .foregroundStyle(tint ?? (onImage ? .white : .primary))
                .frame(width: size, height: size)
                .floating(Circle(), onImage: onImage)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

struct Picture: View {
    let item: Media
    var pixels: CGFloat = 440
    var fit = false
    var backdrop = false
    var cornerRadius: CGFloat = 0
    var darkPlaceholder = false
    @State private var photo: PlatformImage?
    @State private var failed = false
    @State private var request: PHImageRequestID?
    @State private var token = UUID()

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                if !fit {
                    Color.appSecondaryFill
                }
                if let photo {
                    if backdrop {
                        Image(platformImage: photo).resizable().scaledToFill()
                            .frame(width: size.width, height: size.height)
                            .blur(radius: 26).overlay(.black.opacity(0.22))
                    }
                    if fit && cornerRadius > 0 {
                        Image(platformImage: photo)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
                            .frame(maxWidth: size.width, maxHeight: size.height)
                    } else {
                        Image(platformImage: photo)
                            .resizable()
                            .aspectRatio(contentMode: fit ? .fit : .fill)
                            .frame(width: size.width, height: size.height)
                    }
                } else if failed {
                    Button { load() } label: {
                        Image(systemName: "icloud.slash").font(.title2).foregroundStyle(.secondary)
                    }.accessibilityLabel("重新载入")
                } else if pixels > 500 {
                    RoundedRectangle(cornerRadius: max(cornerRadius, 16), style: .continuous)
                        .fill(darkPlaceholder ? Color.white.opacity(0.06) : Color.appSecondaryBackground)
                        .overlay { ProgressView().tint(darkPlaceholder ? .white : nil) }
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
        }
        .onAppear { load() }
        .onChange(of: item.id) { load() }
        .onDisappear { cancel() }
    }

    private func cancel() {
        token = UUID()
        if let request { PhotoImageCache.shared.cancel(request) }
        request = nil
    }

    private func load() {
        cancel()
        failed = false
        let targetSize = CGSize(width: pixels, height: pixels)
        if let cached = PhotoImageCache.shared.cachedImage(for: item.id, targetSize: targetSize) {
            photo = cached
            return
        }
        photo = nil
        let expected = token
        request = PhotoImageCache.shared.loadImage(
            for: item,
            targetSize: targetSize,
            contentMode: fit ? .aspectFit : .aspectFill
        ) { result, isDegraded in
            guard expected == token else { return }
            if let result {
                photo = result
            } else if !isDegraded {
                failed = true
            }
        }
    }
}

struct Thumbnail: View {
    let item: Media
    var body: some View {
        Picture(item: item, pixels: 360)
            .overlay(alignment: .bottomTrailing) {
                if item.isVideo {
                    Text(item.duration)
                        .font(.caption2.bold()).monospacedDigit()
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .foregroundStyle(.white)
                        .background(.black.opacity(0.5), in: Capsule())
                        .padding(5)
                }
            }
    }
}

struct SharePayload: Identifiable {
    let id = UUID()
    let items: [Any]
}

#if os(iOS)
struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#else
@MainActor
enum MacShareService {
    static func present(items: [Any]) {
        guard !items.isEmpty,
              let window = NSApp.keyWindow ?? NSApp.mainWindow,
              let contentView = window.contentView else { return }
        let picker = NSSharingServicePicker(items: items)
        let mouseInWindow = window.mouseLocationOutsideOfEventStream
        let point = contentView.convert(mouseInWindow, from: nil)
        let clampedX = min(max(24, point.x), max(24, contentView.bounds.width - 24))
        let clampedY = min(max(24, point.y), max(24, contentView.bounds.height - 24))
        let rect = NSRect(x: clampedX, y: clampedY, width: 1, height: 1)
        picker.show(relativeTo: rect, of: contentView, preferredEdge: .minY)
    }
}
#endif

extension View {
    @ViewBuilder
    func sharePresenter(payload: Binding<SharePayload?>) -> some View {
        #if os(iOS)
        self.sheet(item: payload) { ActivityShareSheet(items: $0.items) }
        #else
        self.onChange(of: payload.wrappedValue?.id) { _, _ in
            if let items = payload.wrappedValue?.items {
                MacShareService.present(items: items)
                payload.wrappedValue = nil
            }
        }
        #endif
    }
}

struct BatchSizeSheet: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss

    @State private var draftCount: Int = 10
    @State private var textValue: String = "10"
    @FocusState private var fieldFocused: Bool

    private let presets = [5, 10, 15, 20, 30, 50]

    var body: some View {
        VStack(spacing: 20) {
            HStack {
                Label("每组照片数量", systemImage: "slider.horizontal.3")
                    .font(.headline)
                Spacer()
                Text("默认 10 张")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 8)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                ForEach(presets, id: \.self) { count in
                    let selected = draftCount == count
                    Button {
                        fieldFocused = false
                        setDraft(count)
                    } label: {
                        Text("\(count) 张")
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                            .frame(maxWidth: .infinity)
                            .frame(height: 42)
                            .foregroundStyle(selected ? Color.appBackground : Color.primary)
                            .background(
                                selected ? Color.primary : Color.appTertiaryFill,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("batchSize.preset.\(count)")
                }
            }

            HStack(spacing: 14) {
                Text("自定义")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    fieldFocused = false
                    setDraft(draftCount - 1)
                } label: {
                    Image(systemName: "minus")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 36, height: 36)
                        .background(Color.appTertiaryFill, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(draftCount <= 1)
                .accessibilityIdentifier("batchSize.minus")

                HStack(spacing: 4) {
                    TextField("10", text: $textValue)
                        .numericKeyboardIfIOS()
                        .textFieldStyle(.plain)
                        .multilineTextAlignment(.center)
                        .font(.headline.monospacedDigit())
                        .focused($fieldFocused)
                        .frame(width: 52)
                        .accessibilityIdentifier("batchSize.customField")
                        .onChange(of: textValue) { _, newValue in
                            let digits = newValue.filter(\.isNumber)
                            if digits != newValue {
                                textValue = digits
                            }
                            if let parsed = Int(digits) {
                                draftCount = max(1, min(100, parsed))
                            }
                        }
                    Text("张")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(Color.appTertiaryFill, in: Capsule())

                Button {
                    fieldFocused = false
                    setDraft(draftCount + 1)
                } label: {
                    Image(systemName: "plus")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 36, height: 36)
                        .background(Color.appTertiaryFill, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(draftCount >= 100)
                .accessibilityIdentifier("batchSize.plus")
            }

            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Text("取消")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .foregroundStyle(.primary)
                        .background(Color.appTertiaryFill, in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    let finalCount = max(1, min(100, Int(textValue) ?? draftCount))
                    library.batchSize = finalCount
                    dismiss()
                } label: {
                    Text("确认")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .foregroundStyle(Color.appBackground)
                        .background(Color.primary, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("batchSize.confirm")
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        #if os(macOS)
        .frame(width: 400)
        #else
        .presentationDetents([.height(320)])
        .presentationDragIndicator(.visible)
        #endif
        .onAppear {
            setDraft(library.batchSize)
        }
    }

    private func setDraft(_ value: Int) {
        let clamped = max(1, min(100, value))
        draftCount = clamped
        textValue = "\(clamped)"
    }
}

struct DaySheetView: View {
    let anchor: Media
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var viewer: Media?

    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 170), spacing: 3)]

    var body: some View {
        let items = library.day(of: anchor)
        NavigationStack {
            ScrollView {
                if items.isEmpty {
                    ContentUnavailableView("当天暂无其他照片", systemImage: "photo.on.rectangle")
                } else {
                    LazyVGrid(columns: columns, spacing: 3) {
                        ForEach(items) { item in
                            Button { viewer = item } label: {
                                Thumbnail(item: item)
                                    .squarePhoto(6)
                                    .overlay(alignment: .topLeading) {
                                        if item.id == anchor.id {
                                            Text("当前")
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 6).padding(.vertical, 2)
                                                .foregroundStyle(.white)
                                                .background(.black.opacity(0.55), in: Capsule())
                                                .padding(6)
                                        }
                                    }
                                    .overlay(alignment: .bottomLeading) {
                                        if library.favorites.contains(item.id) {
                                            Image(systemName: "heart.fill")
                                                .font(.caption)
                                                .foregroundStyle(.white)
                                                .shadow(radius: 3)
                                                .padding(6)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("全屏查看", systemImage: "arrow.up.left.and.arrow.down.right") {
                                    viewer = item
                                }
                                Button("加入待删除", systemImage: "trash", role: .destructive) {
                                    Task { await library.perform(.trash, on: item.id) }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 8)
                }
            }
            .navigationTitle(anchor.day)
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .fullScreenModal(item: $viewer) { Viewer(item: $0) }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 460)
        #endif
    }
}

#if os(iOS)
private struct LiveView: UIViewRepresentable {
    var photo: PHLivePhoto
    func makeUIView(context: Context) -> PHLivePhotoView {
        let view = PHLivePhotoView()
        view.contentMode = .scaleAspectFit
        view.livePhoto = photo
        view.startPlayback(with: .full)
        return view
    }
    func updateUIView(_ uiView: PHLivePhotoView, context: Context) {}
}

final class AnimatedSequenceLayerView: UIView {
    private let animKey = "framekeep.animated.contents"
    private var sequence: AnimatedSequence?
    private var playing = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        layer.contentsGravity = .resizeAspect
        layer.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func setSequence(_ sequence: AnimatedSequence?) {
        self.sequence = sequence
        layer.removeAnimation(forKey: animKey)
        playing = false
        layer.contents = sequence?.firstFrame
    }

    func startPlaying() {
        guard let sequence, !playing else { return }
        playing = true
        layer.contents = sequence.firstFrame
        layer.removeAnimation(forKey: animKey)
        layer.add(sequence.makeKeyframeAnimation(), forKey: animKey)
    }

    func stopPlaying() {
        playing = false
        layer.removeAnimation(forKey: animKey)
        layer.contents = sequence?.firstFrame
    }
}

private struct AnimatedView: UIViewRepresentable {
    let sequence: AnimatedSequence
    func makeUIView(context: Context) -> AnimatedSequenceLayerView {
        let view = AnimatedSequenceLayerView()
        view.setSequence(sequence)
        view.startPlaying()
        return view
    }
    func updateUIView(_ uiView: AnimatedSequenceLayerView, context: Context) {}
    static func dismantleUIView(_ uiView: AnimatedSequenceLayerView, coordinator: ()) {
        uiView.stopPlaying()
    }
}
#else
private struct LiveView: NSViewRepresentable {
    var photo: PHLivePhoto
    func makeNSView(context: Context) -> PHLivePhotoView {
        let view = PHLivePhotoView()
        view.contentMode = .aspectFit
        view.livePhoto = photo
        view.startPlayback(with: .full)
        return view
    }
    func updateNSView(_ nsView: PHLivePhotoView, context: Context) {}
}

final class AnimatedSequenceLayerView: NSView {
    private let animKey = "framekeep.animated.contents"
    private var sequence: AnimatedSequence?
    private var playing = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.contentsGravity = .resizeAspect
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func makeBackingLayer() -> CALayer {
        let l = CALayer()
        l.contentsGravity = .resizeAspect
        l.masksToBounds = true
        return l
    }

    func setSequence(_ sequence: AnimatedSequence?) {
        self.sequence = sequence
        layer?.removeAnimation(forKey: animKey)
        playing = false
        layer?.contents = sequence?.firstFrame
    }

    func startPlaying() {
        guard let sequence, !playing else { return }
        playing = true
        wantsLayer = true
        layer?.contentsGravity = .resizeAspect
        layer?.contents = sequence.firstFrame
        layer?.removeAnimation(forKey: animKey)
        layer?.add(sequence.makeKeyframeAnimation(), forKey: animKey)
    }

    func stopPlaying() {
        playing = false
        layer?.removeAnimation(forKey: animKey)
        layer?.contents = sequence?.firstFrame
    }
}

private struct AnimatedView: NSViewRepresentable {
    let sequence: AnimatedSequence
    func makeNSView(context: Context) -> AnimatedSequenceLayerView {
        let view = AnimatedSequenceLayerView()
        view.setSequence(sequence)
        view.startPlaying()
        return view
    }
    func updateNSView(_ nsView: AnimatedSequenceLayerView, context: Context) {}
    static func dismantleNSView(_ nsView: AnimatedSequenceLayerView, coordinator: ()) {
        nsView.stopPlaying()
    }
}
#endif

struct Viewer: View {
    let item: Media
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var live: PHLivePhoto?
    @State private var animation: AnimatedSequence?
    @State private var request: PHImageRequestID?
    @State private var error = false
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag = CGSize.zero
    @State private var origin = CGSize.zero
    @State private var active = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let player {
                VideoPlayer(player: player)
            } else if let live {
                LiveView(photo: live)
            } else if let animation {
                AnimatedView(sequence: animation)
            } else {
                Picture(item: item, pixels: 3600, fit: true, darkPlaceholder: true)
                    .scaleEffect(max(1, min(6, zoom * pinch)))
                    .offset(x: origin.width + drag.width, y: origin.height + drag.height)
                    .gesture(
                        MagnifyGesture()
                            .updating($pinch) { v, state, _ in state = v.magnification }
                            .onEnded { value in
                                zoom = min(6, max(1, zoom * value.magnification))
                                if zoom == 1 { origin = .zero }
                            }
                    )
                    .simultaneousGesture(
                        DragGesture()
                            .updating($drag) { value, state, _ in
                                if zoom > 1 { state = value.translation }
                            }
                            .onEnded { value in
                                if zoom > 1 {
                                    origin.width += value.translation.width
                                    origin.height += value.translation.height
                                } else if value.translation.height > 100 {
                                    dismiss()
                                }
                            }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.snappy) {
                            zoom = zoom == 1 ? 2.5 : 1
                            origin = .zero
                        }
                    }
                if error {
                    Label("无法载入动态内容", systemImage: "icloud.slash")
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.thinMaterial, in: Capsule())
                } else if item.isVideo || item.isDynamic {
                    ProgressView().tint(.white)
                }
            }
        }
        .safeAreaInset(edge: .top) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.day).font(.headline).foregroundStyle(.white)
                    if !item.time.isEmpty {
                        Text(item.time).font(.caption).foregroundStyle(.white.opacity(0.65))
                    }
                }
                Spacer()
                MinimalIconButton(title: "关闭", icon: "xmark", onImage: true, size: 38) { dismiss() }
                    .keyboardShortcut(.escape, modifiers: [])
            }
            .padding(.horizontal, 18).padding(.vertical, 8)
            .background(.black.opacity(0.65))
        }
        .preferredColorScheme(.dark)
        .onAppear { active = true; load() }
        .onDisappear {
            active = false
            player?.pause()
            if let request { PHImageManager.default().cancelImageRequest(request) }
        }
    }

    private func load() {
        if item.isVideo || item.isLoopingVideoImage {
            guard let asset = item.asset else { return }
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            request = PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { result, _ in
                Task { @MainActor in
                    guard active else { return }
                    guard let result else { error = true; return }
                    let p = AVPlayer(playerItem: result)
                    player = p
                    p.play()
                }
            }
        } else if item.isLive {
            request = PhotoImageCache.shared.loadLivePhoto(for: item, targetSize: CGSize(width: 1600, height: 1600)) { result in
                guard active else { return }
                live = result
                error = result == nil
            }
        } else if item.isAnimated {
            request = PhotoImageCache.shared.loadAnimatedSequence(for: item) { seq in
                guard active else { return }
                animation = seq
                error = seq == nil
            }
        }
    }
}
