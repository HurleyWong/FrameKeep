import SwiftUI
import PhotosUI

@main
struct FrameKeepApp: App {
    @State private var library = Library()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library)
                .tint(.accentColor)
                #if os(macOS)
                .frame(minWidth: 780, minHeight: 580)
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 1080, height: 740)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandMenu("视图") {
                Button("照片") { library.tab = .photos }
                    .keyboardShortcut("1", modifiers: .command)
                Button("视频") { library.tab = .videos }
                    .keyboardShortcut("2", modifiers: .command)
                Button("统计") { library.tab = .stats }
                    .keyboardShortcut("3", modifiers: .command)
                Divider()
                Button("换三组相册") {
                    library.generatePhotoPacks(allowRevisit: library.unreviewedPhotoCount == 0)
                }
                .keyboardShortcut("r", modifiers: .command)
            }
        }
        #endif
    }
}

struct RootView: View {
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase

    var body: some View {
        @Bindable var library = library
        Group {
            if library.mode == .welcome {
                WelcomeView()
            } else {
                #if os(macOS)
                MacMainShell()
                    .id(library.demo)
                #else
                TabView(selection: $library.tab) {
                    Tab("照片", systemImage: "photo.on.rectangle.angled", value: Library.Tab.photos) {
                        PhotoHomeView()
                    }
                    Tab("视频", systemImage: "play.rectangle", value: Library.Tab.videos) {
                        VideoFeedView()
                    }
                    Tab("统计", systemImage: "chart.bar", value: Library.Tab.stats) {
                        StatsView()
                    }
                    .badge(library.bin.count)
                }
                .id(library.demo)
                #endif
            }
        }
        .task {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-samples") {
                library.showDemo()
                return
            }
            #endif
            await library.start()
        }
        .onChange(of: phase) { _, new in
            if new == .active {
                Task { await library.start() }
            } else if new == .background {
                Task { await library.flushCloudSyncIfNeeded() }
            }
        }
        .modifier(FailureAlert())
    }
}

#if os(macOS)
private struct MacMainShell: View {
    @Environment(Library.self) private var library

    private var isDarkCanvas: Bool {
        library.tab == .photos || library.tab == .videos
    }

    var body: some View {
        VStack(spacing: 0) {
            // Minimal macOS studio tab bar integrated cleanly with hidden title bar
            HStack(spacing: 6) {
                Spacer()
                HStack(spacing: 4) {
                    macTabButton(.photos, title: "照片", icon: "photo.on.rectangle.angled")
                    macTabButton(.videos, title: "视频", icon: "play.rectangle")
                    macTabButton(.stats, title: "统计", icon: "chart.bar", badge: library.bin.count)
                }
                .padding(4)
                .background(
                    isDarkCanvas ? Color.white.opacity(0.08) : Color.primary.opacity(0.06),
                    in: Capsule()
                )
                Spacer()
            }
            .padding(.top, 10)
            .padding(.bottom, 8)
            .background(isDarkCanvas ? Color.black : Color.appGroupedBackground)

            ZStack {
                switch library.tab {
                case .photos:
                    PhotoHomeView()
                case .videos:
                    VideoFeedView()
                case .stats:
                    StatsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(isDarkCanvas ? Color.black : Color.appGroupedBackground)
    }

    private func macTabButton(_ tab: Library.Tab, title: String, icon: String, badge: Int = 0) -> some View {
        let active = library.tab == tab
        return Button {
            withAnimation(.snappy(duration: 0.2)) {
                library.tab = tab
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.medium))
                Text(title)
                    .font(.subheadline.weight(.medium))
                if badge > 0 {
                    Text("\(badge)")
                        .font(.caption2.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.red, in: Capsule())
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 30)
            .foregroundStyle(active ? (isDarkCanvas ? Color.black : Color.appBackground) : (isDarkCanvas ? Color.white.opacity(0.76) : Color.primary.opacity(0.75)))
            .background(
                active ? (isDarkCanvas ? Color.white : Color.primary) : Color.clear,
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("mac.tab.\(tab.rawValue)")
    }
}
#endif

struct FailureAlert: ViewModifier {
    @Environment(Library.self) private var library
    func body(content: Content) -> some View {
        content.alert(
            "操作未完成",
            isPresented: Binding(
                get: { library.error != nil },
                set: { if !$0 { library.error = nil } }
            )
        ) {
            Button("好") { library.error = nil }
        } message: {
            Text(library.error ?? "")
        }
    }
}

struct WelcomeView: View {
    @Environment(Library.self) private var library
    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: 48)
                    ZStack {
                        forPhoto(3, angle: -12, x: -0.20)
                        forPhoto(2, angle: 12, x: 0.20)
                        forPhoto(0, angle: -2, x: 0)
                            .offset(y: -10)
                    }
                    .aspectRatio(1.35, contentMode: .fit)
                    .frame(maxWidth: 380)

                    Spacer(minLength: 36)
                    Text("拾影")
                        .font(.system(size: 40, weight: .bold, design: .rounded))
                    Text("随机遇见旧时光，顺手留住好瞬间。")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .padding(.top, 10)

                    Spacer(minLength: 36)
                    VStack(alignment: .leading, spacing: 16) {
                        Label("照片三组随机翻看，支持直接缩放、实况长按播放与上滑删除", systemImage: "photo.on.rectangle.angled")
                        Label("视频像刷短视频一样上下切换，右侧喜欢、分享与删除", systemImage: "play.rectangle")
                        Label("所有整理仅在本机进行，删除前再次确认", systemImage: "lock.shield")
                    }
                    .labelStyle(AlignedIconStyle())
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                    Spacer(minLength: 42)
                    ConnectButton()
                    Button("先试试演示模式") { library.showDemo() }
                        .accessibilityIdentifier("demo")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(minHeight: 48)
                        .padding(.top, 6)
                }
                .frame(maxWidth: 420, minHeight: max(0, geo.size.height - 32))
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 28)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color.appBackground.ignoresSafeArea())
    }

    private func forPhoto(_ i: Int, angle: Double, x: CGFloat) -> some View {
        GeometryReader { geo in
            let width = geo.size.width
            if let image = PlatformImage.bundledSample(named: "sample\(i).jpg") {
                Image(platformImage: image)
                    .resizable().scaledToFill()
                    .frame(width: width * 0.48, height: width * 0.62)
                    .clipShape(.rect(cornerRadius: 20, style: .continuous))
                    .padding(4)
                    .background(Color.appBackground, in: .rect(cornerRadius: 24, style: .continuous))
                    .shadow(color: .black.opacity(0.12), radius: 14, y: 8)
                    .rotationEffect(.degrees(angle))
                    .position(x: width * (0.5 + x), y: geo.size.height / 2)
            }
        }
        .accessibilityHidden(true)
    }
}

struct AlignedIconStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.icon
                .foregroundStyle(Color.primary)
                .font(.body)
                .frame(width: 24)
            configuration.title
        }
    }
}

struct ConnectButton: View {
    @Environment(Library.self) private var library
    @Environment(\.openURL) private var openURL
    var blocked: Bool { library.status == .restricted || library.status == .denied }

    var body: some View {
        Button {
            if blocked {
                if let url = PlatformSystem.photosSettingsURL { openURL(url) }
            } else {
                Task { await library.connect() }
            }
        } label: {
            Label(
                blocked ? "前往设置允许照片访问" : "打开我的照片",
                systemImage: blocked ? "gear" : "photo.on.rectangle"
            )
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
        }
        .callToAction()
        .accessibilityIdentifier("connect")
    }
}
