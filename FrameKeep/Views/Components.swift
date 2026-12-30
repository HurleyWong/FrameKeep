import SwiftUI
import PhotosUI
import AVKit
import ImageIO

extension View {
    @ViewBuilder
    func floating<S: Shape>(_ shape: S, onImage: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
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
        if #available(iOS 26.0, *) {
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
    @State private var photo: UIImage?
    @State private var failed = false
    @State private var request: PHImageRequestID?
    @State private var token = UUID()

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                if !fit {
                    Color(.secondarySystemFill)
                }
                if let photo {
                    if backdrop {
                        Image(uiImage: photo).resizable().scaledToFill()
                            .frame(width: size.width, height: size.height)
                            .blur(radius: 26).overlay(.black.opacity(0.22))
                    }
                    if fit && cornerRadius > 0 {
                        Image(uiImage: photo)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
                            .shadow(color: .black.opacity(0.10), radius: 18, y: 10)
                            .frame(maxWidth: size.width, maxHeight: size.height)
                    } else {
                        Image(uiImage: photo)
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
                        .fill(darkPlaceholder ? Color.white.opacity(0.06) : Color(.secondarySystemBackground))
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
        if let request { PHImageManager.default().cancelImageRequest(request) }
        request = nil
    }

    private func load() {
        cancel()
        failed = false
        photo = nil
        guard let asset = item.asset else {
            let name = item.demoVideo ? "sample\(abs(item.id.hashValue) % 8).jpg" : item.id + ".jpg"
            photo = UIImage(named: name)
            return
        }
        let expected = token
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        request = PHImageManager.default().requestImage(
            for: asset,
            targetSize: CGSize(width: pixels, height: pixels),
            contentMode: fit ? .aspectFit : .aspectFill,
            options: options
        ) { result, info in
            let done = (info?[PHImageResultIsDegradedKey] as? Bool) != true
            Task { @MainActor in
                guard expected == token else { return }
                if let result { photo = result }
                else if done { failed = true }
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

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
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
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .fullScreenCover(item: $viewer) { Viewer(item: $0) }
        }
    }
}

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

struct Viewer: View {
    let item: Media
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var live: PHLivePhoto?
    @State private var animation: UIImage?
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
                Picture(item: item, pixels: 3600, fit: true)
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
                    Text(item.day).font(.headline)
                    if !item.time.isEmpty {
                        Text(item.time).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                MinimalIconButton(title: "关闭", icon: "xmark", onImage: true, size: 38) { dismiss() }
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
                    let image = data.flatMap(Self.decodeAnimation)
                    await MainActor.run { animation = image; error = image == nil }
                }
            }
        }
    }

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
}
