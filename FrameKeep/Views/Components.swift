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
            self.background(.black.opacity(0.34), in: shape)
        } else {
            self.background(.background, in: shape)
                .overlay(shape.stroke(.primary.opacity(0.07), lineWidth: 0.7))
                .shadow(color: .black.opacity(0.05), radius: 6, y: 2)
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

    func squarePhoto(_ radius: CGFloat = 12) -> some View {
        Color.clear.aspectRatio(1, contentMode: .fit).overlay { self }
            .clipShape(.rect(cornerRadius: radius))
    }
}

struct RoundButton: View {
    let title: String
    let icon: String
    var onImage = false
    var color: Color?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 18, weight: .medium))
                .foregroundStyle(color ?? (onImage ? .white : .primary))
                .frame(width: 44, height: 44)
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
    @State private var photo: UIImage?
    @State private var failed = false
    @State private var request: PHImageRequestID?
    @State private var token = UUID()

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                Color(.secondarySystemFill)
                if let photo {
                    if backdrop {
                        Image(uiImage: photo).resizable().scaledToFill()
                            .frame(width: size.width, height: size.height)
                            .blur(radius: 24).overlay(.black.opacity(0.24))
                    }
                    let imageRatio = photo.size.width / max(1, photo.size.height)
                    let frameRatio = size.width / max(1, size.height)
                    let similar = backdrop && abs(frameRatio / imageRatio - 1) < 0.075
                    Image(uiImage: photo).resizable().aspectRatio(contentMode: fit && !similar ? .fit : .fill)
                        .frame(width: size.width, height: size.height)
                } else if failed {
                    Button { load() } label: {
                        Image(systemName: "icloud.slash").font(.title2)
                    }.accessibilityLabel("重新载入")
                } else if pixels > 500 {
                    ProgressView()
                }
            }
            .frame(width: size.width, height: size.height).clipped()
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
        guard let asset = item.asset else { photo = UIImage(named: item.id + ".jpg"); return }
        let expected = token
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        request = PHImageManager.default().requestImage(
            for: asset, targetSize: CGSize(width: pixels, height: pixels),
            contentMode: fit ? .aspectFit : .aspectFill, options: options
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
        Picture(item: item)
            .overlay(alignment: .bottomTrailing) {
                if item.isVideo {
                    Text(item.duration).font(.caption2.bold()).monospacedDigit()
                        .padding(4).foregroundStyle(.white).background(.black.opacity(0.45), in: Capsule()).padding(5)
                }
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
            if let player { VideoPlayer(player: player) }
            else if let live { LiveView(photo: live) }
            else if let animation { AnimatedView(image: animation) }
            else {
                Picture(item: item, pixels: 3600, fit: true)
                    .scaleEffect(max(1, min(6, zoom * pinch)))
                    .offset(x: origin.width + drag.width, y: origin.height + drag.height)
                    .gesture(MagnifyGesture().updating($pinch) { v, state, _ in state = v.magnification }
                        .onEnded { value in
                            zoom = min(6, max(1, zoom * value.magnification))
                            if zoom == 1 { origin = .zero }
                        })
                    .simultaneousGesture(DragGesture().updating($drag) { value, state, _ in
                        if zoom > 1 { state = value.translation }
                    }.onEnded { value in
                        if zoom > 1 {
                            origin.width += value.translation.width
                            origin.height += value.translation.height
                        } else if value.translation.height > 110 { dismiss() }
                    })
                    .onTapGesture(count: 2) { withAnimation { zoom = zoom == 1 ? 2.5 : 1; origin = .zero } }
                if error { Label("无法载入动态内容", systemImage: "icloud.slash").padding().background(.thinMaterial, in: Capsule()) }
                else if item.isVideo || item.isLive || item.isAnimated { ProgressView().tint(.white) }
            }
        }
        .safeAreaInset(edge: .top) {
            HStack {
                Text(item.day).font(.headline)
                Spacer()
                RoundButton(title: "关闭", icon: "xmark", onImage: true) { dismiss() }
            }.padding(.horizontal).padding(.vertical, 6).background(.black)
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
            request = manager.requestLivePhoto(for: asset, targetSize: CGSize(width: 1600, height: 1600),
                                               contentMode: .aspectFit, options: options) { result, _ in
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

    // Bound the decoded animation to keep long files from exhausting memory.
    nonisolated private static func decodeAnimation(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard (2...240).contains(count) else { return nil }
        let width = min(800, Int(sqrt(16_000_000 / Double(count))))
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceThumbnailMaxPixelSize: width] as CFDictionary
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
