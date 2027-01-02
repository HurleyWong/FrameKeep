import SwiftUI
import PhotosUI
import AVKit
import ImageIO
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor
final class PhotoImageCache {
    static let shared = PhotoImageCache()

    private let cache = NSCache<NSString, PlatformImage>()
    private let liveCache = NSCache<NSString, PHLivePhoto>()
    private let manager = PHCachingImageManager()

    private init() {
        cache.countLimit = 80
        cache.totalCostLimit = 220 * 1024 * 1024
        liveCache.countLimit = 12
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

private struct AnimatedView: UIViewRepresentable {
    let image: UIImage
    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView(image: image)
        view.contentMode = .scaleAspectFit
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }
    func updateUIView(_ uiView: UIImageView, context: Context) {}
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

private struct AnimatedView: NSViewRepresentable {
    let image: NSImage
    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView(image: image)
        view.imageScaling = .scaleProportionallyUpOrDown
        view.animates = true
        return view
    }
    func updateNSView(_ nsView: NSImageView, context: Context) {
        nsView.image = image
        nsView.animates = true
    }
}
#endif

struct Viewer: View {
    let item: Media
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var live: PHLivePhoto?
    @State private var animation: PlatformImage?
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
                AnimatedView(image: animation)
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
                } else if item.isVideo || item.isLive || item.isAnimated {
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
        guard let asset = item.asset else { return }
        let manager = PHImageManager.default()
        if item.isVideo {
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            request = manager.requestPlayerItem(forVideo: asset, options: options) { result, _ in
                Task { @MainActor in
                    guard active else { return }
                    guard let result else { error = true; return }
                    player = AVPlayer(playerItem: result)
                    player?.play()
                }
            }
        } else if item.isLive {
            let options = PHLivePhotoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            request = manager.requestLivePhoto(
                for: asset,
                targetSize: CGSize(width: 1600, height: 1600),
                contentMode: .aspectFit,
                options: options
            ) { result, _ in
                Task { @MainActor in live = result; error = result == nil }
            }
        } else if item.isAnimated {
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            request = manager.requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
                Task.detached {
                    #if os(iOS)
                    let image = data.flatMap(Self.decodeAnimation)
                    #else
                    let image = data.flatMap { NSImage(data: $0) }
                    #endif
                    await MainActor.run { animation = image; error = image == nil }
                }
            }
        }
    }

    #if os(iOS)
    nonisolated private static func decodeAnimation(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard (2...240).contains(count) else { return nil }
        let width = min(800, Int(sqrt(16_000_000 / Double(count))))
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: width
        ] as CFDictionary
        var frames = [UIImage]()
        var duration = 0.0
        for i in 0..<count {
            guard let frame = CGImageSourceCreateThumbnailAtIndex(source, i, options) else { continue }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any]
            let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            duration += max(0.02, gif?[kCGImagePropertyGIFDelayTime] as? Double ?? 0.1)
            frames.append(UIImage(cgImage: frame))
        }
        return UIImage.animatedImage(with: frames, duration: duration)
    }
    #endif
}
