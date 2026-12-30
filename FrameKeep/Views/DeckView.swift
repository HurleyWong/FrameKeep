import SwiftUI

struct Session: Identifiable {
    let id = UUID()
    let title: String
    let ids: [String]
}

struct DeckView: View {
    var session: Session?
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var visited: Set<String> = []
    @State private var skipped: Set<String> = []
    @State private var focus: String?
    @State private var showSettings = false
    @State private var showNew = false
    @State private var compare: Media?
    @State private var day: Media?
    @State private var fullPhoto: Media?
    @State private var feedback = 0
    @State private var inFlight = false

    private var queue: [Media] {
        if let session {
            return session.ids.compactMap { id in
                guard !visited.contains(id), !library.ledger.pending.contains(id) else { return nil }
                return library.index[id]
            }
        }
        let matches = library.matching(library.scope).filter { !library.ledger.kept.contains($0.id) }
        return library.oldestFirst ? Array(matches.reversed()) : matches
    }

    var body: some View {
        let candidates = queue.filter { !skipped.contains($0.id) }
        let item = focus.flatMap { id in candidates.first { $0.id == id } } ?? candidates.first
        GeometryReader { geo in
            let short = geo.size.height < 490 || typeSize.isAccessibilitySize
            ScrollView {
                VStack(spacing: 14) {
                    header(remaining: candidates.count)
                    if let item {
                        photoArea(item)
                            .frame(minHeight: short ? 320 : 200, maxHeight: .infinity)
                            .padding(.horizontal, 14)
                        albumBar(item)
                        decisionBar(item).padding(.horizontal, 18)
                    } else {
                        emptyState
                    }
                }
                .padding(.top, 8).padding(.bottom, 14)
                .frame(maxWidth: 680, minHeight: geo.size.height,
                       maxHeight: short ? nil : geo.size.height)
                .frame(maxWidth: .infinity)
            }
            .scrollDisabled(!short)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .sensoryFeedback(.impact(weight: .light), trigger: feedback)
        .onChange(of: library.scope) { skipped = []; focus = nil }
        .onChange(of: library.oldestFirst) { skipped = []; focus = nil }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(item: $compare) { CompareView(item: $0).modifier(FailureAlert()) }
        .sheet(item: $day) { photo in
            NavigationStack {
                CollectionView(title: photo.day, source: .day(photo))
                    .toolbar { Button("完成") { day = nil } }
            }
        }
        .fullScreenCover(item: $fullPhoto) { Viewer(item: $0) }
        .modifier(CreateAlbum(visible: $showNew))
    }

    private func header(remaining: Int) -> some View {
        @Bindable var library = library
        return HStack(spacing: 10) {
            if session != nil {
                RoundButton(title: "结束回顾", icon: "xmark") { dismiss() }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 8) {
                    Text(session?.title ?? "整理").font(.title.bold()).lineLimit(1).minimumScaleFactor(0.6)
                    if library.demo && session == nil {
                        Text("演示").font(.caption2.bold()).foregroundStyle(.tint)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color.accentColor.opacity(0.1), in: Capsule())
                    }
                }
                Text("\(session == nil ? library.scope.rawValue : "本轮") · 还剩 \(remaining) 项")
                    .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                    .accessibilityIdentifier("remaining")
            }
            Spacer()
            if library.loading || library.busy { ProgressView().controlSize(.small) }
            if session == nil {
                Menu {
                    Picker("筛选项目", selection: $library.scope) {
                        ForEach(Scope.allCases) { scope in
                            Label(scope.rawValue, systemImage: scope.symbol).tag(scope)
                        }
                    }
                    Picker("顺序", selection: $library.oldestFirst) {
                        Text("从新到旧").tag(false)
                        Text("从旧到新").tag(true)
                    }
                } label: {
                    Image(systemName: library.scope == .all ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                        .font(.title3.weight(.medium)).frame(width: 44, height: 44)
                        .foregroundStyle(library.scope == .all ? Color.primary : .accentColor).floating(Circle())
                }.accessibilityLabel("筛选与排序")
                RoundButton(title: "设置", icon: "gearshape") { showSettings = true }
            }
        }.padding(.horizontal, 20).padding(.vertical, 3)
    }

    @ViewBuilder private var emptyState: some View {
        if library.loading {
            ProgressView("正在读取照片…").frame(maxHeight: .infinity)
        } else {
            let noPhotos = library.items.isEmpty && !library.demo
            ContentUnavailableView {
                Label(noPhotos ? "还没有可用的照片" : "这一轮整理完了",
                      systemImage: noPhotos ? "photo.on.rectangle" : "checkmark.circle.fill")
                    .foregroundStyle(Color.accentColor)
            } description: {
                Text(noPhotos ? "你可以在设置中更改照片权限或刷新图库。" :
                    "图库中已处理 \(library.reviewedCount) 项，\(library.bin.count) 项待删除。")
            } actions: {
                if !skipped.isEmpty {
                    Button("再看跳过的项目") { skipped = [] }.callToAction()
                } else if session != nil {
                    Button("完成") { dismiss() }.callToAction()
                } else if library.scope != .all {
                    Button("显示全部项目") { library.scope = .all }.callToAction()
                } else if noPhotos || library.items.isEmpty {
                    Button("打开设置") { showSettings = true }.callToAction()
                } else {
                    Button("去回顾") { library.tab = 1 }.callToAction()
                }
                if library.canUndo { Button("撤销上一步", action: undo) }
            }.frame(maxHeight: .infinity)
        }
    }

    private func photoArea(_ item: Media) -> some View {
        SwipeCard(item: item, favorite: library.favorites.contains(item.id),
                  allowCompare: library.items.count > 1,
                  view: { fullPhoto = item }, day: { day = item }, compare: { compare = item },
                  star: { run(.favorite(!library.favorites.contains(item.id)), on: item, advance: false) },
                  decide: { decide($0, item) })
            .id(item.id)
            .disabled(library.busy || inFlight)
    }

    private func albumBar(_ item: Media) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 9) {
                Button { showNew = true } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus").fontWeight(.medium)
                        if library.albums.isEmpty { Text("新建相簿") }
                    }.frame(minWidth: 44, minHeight: 44)
                        .padding(.horizontal, library.albums.isEmpty ? 12 : 0)
                        .background(Color.accentColor.opacity(0.10), in: Capsule())
                }.accessibilityLabel("新建相簿")
                ForEach(library.albums) { album in
                    let included = album.members.contains(item.id)
                    Button { run(.file(album.id), on: item) } label: {
                        HStack(spacing: 8) {
                            if let id = album.cover, let cover = library.index[id] {
                                Picture(item: cover, pixels: 130).frame(width: 32, height: 32)
                                    .clipShape(.rect(cornerRadius: 10))
                            } else {
                                Image(systemName: "rectangle.stack").frame(width: 32, height: 32)
                            }
                            Text(album.name).font(.subheadline.weight(.medium))
                                .lineLimit(1).frame(maxWidth: 160)
                            if included { Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint) }
                        }.padding(.leading, 6).padding(.trailing, 13).frame(height: 44)
                            .background(.background, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(included)
                    .accessibilityLabel(included ? "已在\(album.name)中" : "归入\(album.name)")
                }
            }.padding(.horizontal, 16).padding(.vertical, 2)
        }.disabled(library.busy || inFlight)
    }

    private func decisionBar(_ item: Media) -> some View {
        HStack(spacing: 12) {
            RoundButton(title: "撤销上一步", icon: "arrow.uturn.backward", action: undo)
                .disabled(!library.canUndo)
                .opacity(library.canUndo ? 1 : 0.42)
                .accessibilityIdentifier("undo")
            Button { decide(.trash, item) } label: {
                Label("待删除", systemImage: "trash")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 54)
                    .foregroundStyle(.red).background(.red.opacity(0.1), in: Capsule())
            }.accessibilityIdentifier("deck.trash")
            Button { decide(.keep, item) } label: {
                Label("保留", systemImage: "checkmark")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 54)
                    .foregroundStyle(.white).background(Color(red: 0.015, green: 0.46, blue: 0.40), in: Capsule())
            }.accessibilityIdentifier("keep")
            RoundButton(title: "跳过", icon: "forward.end") { decide(.skip, item) }
                .accessibilityIdentifier("skip")
        }
        .buttonStyle(.plain).lineLimit(1).minimumScaleFactor(0.72)
        .disabled(library.busy || inFlight)
    }

    private func decide(_ direction: Swipe, _ item: Media) {
        switch direction {
        case .skip: skipped.insert(item.id); feedback += 1
        case .keep: run(.keep, on: item)
        case .trash: run(.trash, on: item)
        }
    }

    private func run(_ action: Library.Action, on item: Media, advance: Bool = true) {
        guard !inFlight else { return }
        inFlight = true
        Task {
            if await library.perform(action, on: item.id) {
                if advance { visited.insert(item.id); focus = nil }
                feedback += 1
            }
            inFlight = false
        }
    }

    private func undo() {
        Task {
            if let id = await library.undo() {
                visited.remove(id)
                skipped.remove(id)
                focus = id
                feedback += 1
            }
        }
    }
}

private struct SwipeCard: View {
    let item: Media
    let favorite: Bool
    let allowCompare: Bool
    let view: () -> Void
    let day: () -> Void
    let compare: () -> Void
    let star: () -> Void
    let decide: (Swipe) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var offset = CGSize.zero

    var body: some View {
        GeometryReader { geo in
            let threshold = min(86, geo.size.width * 0.22)
            let outcome = Swipe.resolve(x: offset.width, y: offset.height, threshold: threshold)
            ZStack {
                Picture(item: item, pixels: 1800, fit: true, backdrop: true)
                LinearGradient(stops: [.init(color: .clear, location: 0.63),
                                       .init(color: .black.opacity(0.68), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                ZStack {
                    Color.clear.contentShape(Rectangle())
                    if item.isVideo {
                        Image(systemName: "play.fill").font(.title2)
                            .foregroundStyle(.white).frame(width: 62, height: 62)
                            .floating(Circle(), onImage: true)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { star() }
                .onTapGesture(perform: view)
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { view() }
                .simultaneousGesture(MagnifyGesture().onEnded { value in
                    if value.magnification < 0.78, item.date != nil { day() }
                    if value.magnification > 1.25 { view() }
                })
                .accessibilityLabel("全屏预览").accessibilityIdentifier("photo")
                VStack {
                    HStack {
                        if allowCompare {
                            RoundButton(title: "对比相邻照片", icon: "rectangle.split.2x1", onImage: true, action: compare)
                        }
                        Spacer()
                        RoundButton(title: "放大", icon: "arrow.up.left.and.arrow.down.right", onImage: true, action: view)
                    }
                    Spacer()
                    HStack(alignment: .center) {
                        Button(action: day) {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 5) {
                                    Text(item.day).font(.title3.bold())
                                    if item.date != nil { Image(systemName: "chevron.right").font(.caption.bold()) }
                                }
                                HStack(spacing: 8) {
                                    Text(item.time)
                                    if item.isVideo { Label(item.duration, systemImage: "video.fill") }
                                    if item.isLive { Label("实况", systemImage: "livephoto") }
                                    if item.isAnimated { Text("GIF") }
                                }.font(.subheadline).opacity(0.88)
                            }.padding(.leading, 5)
                        }.disabled(item.date == nil).accessibilityLabel("回到那天，\(item.day)")
                            .accessibilityIdentifier("deck.day")
                        Spacer()
                        RoundButton(title: favorite ? "取消收藏" : "收藏", icon: favorite ? "heart.fill" : "heart",
                                    onImage: true, color: favorite ? .pink : .white, action: star)
                            .accessibilityIdentifier("favorite")
                    }.padding(.bottom, 6)
                }.padding(14).foregroundStyle(.white)
                if let outcome {
                    Label(outcome == .keep ? "保留" : outcome == .trash ? "待删除" : "跳过",
                          systemImage: outcome == .keep ? "checkmark" : outcome == .trash ? "trash" : "forward.end")
                        .font(.title3.bold()).padding().foregroundStyle(.white)
                        .background(outcome == .keep ? Color.teal : outcome == .trash ? Color.red : Color.gray,
                                    in: Capsule()).allowsHitTesting(false)
                }
            }
            .buttonStyle(.plain)
            .clipShape(.rect(cornerRadius: 28))
            .shadow(color: .black.opacity(0.08), radius: 7, y: 4)
            .rotationEffect(.degrees(reduceMotion ? 0 : offset.width / 32))
            .offset(x: reduceMotion ? 0 : offset.width * 0.63, y: reduceMotion ? 0 : offset.height * 0.45)
            .simultaneousGesture(DragGesture(minimumDistance: 18)
                .updating($offset) { value, state, _ in state = value.translation }
                .onEnded { value in
                    if let action = Swipe.resolve(x: value.translation.width, y: value.translation.height,
                                                  threshold: threshold) { decide(action) }
                })
        }
    }
}
