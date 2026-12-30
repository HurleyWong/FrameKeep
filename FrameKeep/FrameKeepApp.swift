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
        }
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
                TabView(selection: $library.tab) {
                    Tab("整理", systemImage: "square.stack.3d.up", value: 0) { DeckView() }
                    Tab("回顾", systemImage: "shuffle", value: 1) { MemoriesView() }
                    Tab("相簿", systemImage: "rectangle.stack", value: 2) { AlbumsView() }
                    Tab("待删除", systemImage: "trash", value: 3) { BinView() }
                        .badge(library.bin.count)
                }
                .id(library.demo)
            }
        }
        .task {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-samples") { library.showDemo(); return }
            #endif
            await library.start()
        }
        .onChange(of: phase) { _, new in
            if new == .active { Task { await library.start() } }
        }
        .modifier(FailureAlert())
    }
}

struct FailureAlert: ViewModifier {
    @Environment(Library.self) private var library
    func body(content: Content) -> some View {
        content.alert("操作未完成", isPresented: Binding(get: { library.error != nil },
                                                 set: { if !$0 { library.error = nil } })) {
            Button("好") { library.error = nil }
        } message: { Text(library.error ?? "") }
    }
}

struct WelcomeView: View {
    @Environment(Library.self) private var library
    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: 42)
                    ZStack {
                        forPhoto(3, angle: -15, x: -0.217)
                        forPhoto(2, angle: 14, x: 0.217)
                        forPhoto(0, angle: -4, x: 0)
                            .offset(y: -11)
                    }.aspectRatio(1.32, contentMode: .fit).frame(maxWidth: 430)
                    Spacer(minLength: 34)
                    Text("拾影").font(.system(size: 43, weight: .bold, design: .rounded))
                    Text("一张张整理，偶尔遇见从前。")
                        .font(.title3).foregroundStyle(.secondary).padding(.top, 10)
                    Spacer(minLength: 36)
                    VStack(alignment: .leading, spacing: 16) {
                        Label("左滑待删除，右滑保留，上滑跳过", systemImage: "hand.draw")
                        Label("轻点相簿归档，随时撤销上一步", systemImage: "rectangle.stack.badge.plus")
                        Label("仅在本机整理，删除前再次确认", systemImage: "lock.shield")
                    }
                    .labelStyle(AlignedIconStyle())
                    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    Spacer(minLength: 42)
                    ConnectButton()
                    Button("先试试演示照片") { library.showDemo() }
                        .accessibilityIdentifier("demo")
                        .font(.headline).frame(minHeight: 54).padding(.top, 4)
                }
                .frame(maxWidth: 440, minHeight: geo.size.height - 32)
                .padding(.vertical, 16).frame(maxWidth: .infinity)
                .padding(.horizontal, 26)
            }.scrollBounceBehavior(.basedOnSize)
        }
        .background(LinearGradient(colors: [.mint.opacity(0.14), Color(.systemBackground)],
                                   startPoint: .topLeading, endPoint: .center).ignoresSafeArea())
    }

    private func forPhoto(_ i: Int, angle: Double, x: CGFloat) -> some View {
        GeometryReader { geo in
            let width = geo.size.width
            Image(uiImage: UIImage(named: "sample\(i).jpg") ?? UIImage())
                .resizable().scaledToFill()
                .frame(width: width * 0.51, height: width * 0.65)
                .clipShape(.rect(cornerRadius: 22))
                .padding(5).background(.white, in: .rect(cornerRadius: 27))
                .shadow(color: .black.opacity(0.16), radius: 14, y: 10)
                .rotationEffect(.degrees(angle))
                .position(x: width * (0.5 + x), y: geo.size.height / 2)
        }.accessibilityHidden(true)
    }
}

struct AlignedIconStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.icon.foregroundStyle(Color.accentColor).font(.title3).frame(width: 25)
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
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            } else { Task { await library.connect() } }
        } label: {
            Label(blocked ? "前往设置允许照片访问" : "打开我的照片", systemImage: blocked ? "gear" : "photo.on.rectangle")
                .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 5)
        }.callToAction().accessibilityIdentifier("connect")
    }
}

struct SettingsView: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var confirmReset = false

    var body: some View {
        NavigationStack {
            Form {
                if library.demo {
                    Section("演示模式") {
                        Text("正在使用 8 张内置照片。演示中的收藏、归类和删除都不会更改系统图库。")
                        ConnectButton()
                        Button("重新体验演示") { library.showDemo(); dismiss() }
                    }
                } else {
                    Section("照片访问") {
                        LabeledContent("权限", value: library.status == .limited ? "部分照片" : "完整图库")
                        if library.status == .limited {
                            Button("更改所选照片") { chooseMore() }
                        }
                        Button("刷新图库") { Task { await library.reload(); dismiss() } }
                    }
                }
                Section("整理进度") {
                    LabeledContent("已处理", value: "\(library.reviewedCount) / \(library.items.count)")
                    LabeledContent("待删除", value: "\(library.bin.count)")
                    Button("重置保留记录", role: .destructive) { confirmReset = true }
                }
                Section("手势") {
                    Label("左滑加入待删除，右滑保留", systemImage: "arrow.left.and.right")
                    Label("上滑暂时跳过", systemImage: "arrow.up")
                    Label("轻点照片看大图，双击切换收藏", systemImage: "calendar")
                    Label("捏合照片或轻点日期回到那天", systemImage: "hand.pinch")
                    Label("轻点相簿即可归类并保留", systemImage: "rectangle.stack.badge.plus")
                }
                Section("隐私与同步") {
                    Text("拾影不上传你的照片。收藏、相簿和已确认的删除会写入系统照片，并可能随 iCloud 照片同步。保留记录和待删除清单只存放在此设备。")
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
            .alert("重新整理已保留的项目？", isPresented: $confirmReset) {
                Button("重置", role: .destructive) { library.resetProgress() }
                Button("取消", role: .cancel) {}
            } message: { Text("将清除保留和撤销记录。待删除清单、系统相簿和收藏不变。") }
        }
    }

    private func chooseMore() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              var controller = scene.keyWindow?.rootViewController else { return }
        while let next = controller.presentedViewController { controller = next }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: controller)
    }
}

struct CreateAlbum: ViewModifier {
    @Environment(Library.self) private var library
    @Binding var visible: Bool
    @State private var name = ""
    func body(content: Content) -> some View {
        content.alert("新建相簿", isPresented: $visible) {
            TextField("相簿名称", text: $name)
            Button("取消", role: .cancel) { name = "" }
            Button("创建") {
                let title = name
                name = ""
                Task { await library.create(title) }
            }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
}
