import SwiftUI

private let albumColumns = [GridItem(.adaptive(minimum: 150, maximum: 240), spacing: 14)]
let photoColumns = [GridItem(.adaptive(minimum: 108, maximum: 175), spacing: 4)]

private struct Tile: View {
    let cover: Media?
    let title: String
    let count: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if let cover { Picture(item: cover, pixels: 680) }
                else {
                    ZStack {
                        Color(.secondarySystemFill)
                        Image(systemName: "rectangle.stack").font(.largeTitle).foregroundStyle(.tertiary)
                    }
                }
            }.squarePhoto(20)
            Text(title).font(.headline).lineLimit(1)
            Text("\(count) 项").font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

struct MemoriesView: View {
    @Environment(Library.self) private var library
    @State private var session: Session?
    @State private var cover: String?
    var body: some View {
        NavigationStack {
            let photos = library.available
            let calendar = Calendar.current
            let today = Date.now
            let anniversary = photos.filter { item in
                guard let date = item.date else { return false }
                return calendar.component(.year, from: date) < calendar.component(.year, from: today) &&
                    calendar.dateComponents([.month, .day], from: date) == calendar.dateComponents([.month, .day], from: today)
            }
            ScrollView {
                if photos.isEmpty {
                    ContentUnavailableView("暂无可回顾的项目", systemImage: "photo.on.rectangle")
                } else {
                    VStack(alignment: .leading, spacing: 22) {
                        Button {
                            session = Session(title: "随机回顾", ids: photos.map(\.id).shuffled())
                        } label: {
                            ZStack(alignment: .bottomLeading) {
                                if let hero = photos.first(where: { $0.id == cover }) ?? photos.last {
                                    Picture(item: hero, pixels: 1600)
                                }
                                LinearGradient(colors: [.clear, .black.opacity(0.64)],
                                               startPoint: .center, endPoint: .bottom)
                                HStack {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text("随机回顾").font(.title.bold())
                                        Text("从 \(photos.count) 个瞬间中随机抽取").font(.subheadline)
                                    }
                                    Spacer()
                                    Image(systemName: "shuffle").font(.title2.weight(.semibold))
                                        .frame(width: 56, height: 56).floating(Circle(), onImage: true)
                                }.foregroundStyle(.white).padding(20)
                            }.frame(height: 280).clipShape(.rect(cornerRadius: 26))
                        }.buttonStyle(.plain).accessibilityIdentifier("memories.shuffle")
                        if let first = anniversary.first {
                            NavigationLink {
                                CollectionView(title: "往年今日", source: .ids(anniversary.map(\.id)))
                            } label: {
                                HStack(spacing: 14) {
                                    Picture(item: first).frame(width: 66, height: 66).clipShape(.rect(cornerRadius: 15))
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text("往年今日").font(.headline)
                                        Text("\(today.formatted(.dateTime.locale(.china).month().day())) · \(anniversary.count) 项")
                                            .font(.subheadline).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.subheadline.weight(.medium)).foregroundStyle(.tertiary)
                                }
                            }.buttonStyle(.plain)
                        }
                        Text("按月回顾").font(.title2.bold())
                        MonthGrid(photos: photos)
                    }
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .frame(maxWidth: 850).frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("回顾")
            .fullScreenCover(item: $session, onDismiss: { cover = library.available.randomElement()?.id }) {
                DeckView(session: $0).modifier(FailureAlert())
            }
        }
    }
}

private struct MonthGrid: View {
    let photos: [Media]
    @State private var groups: [(name: String, items: [Media])] = []

    var body: some View {
        LazyVGrid(columns: albumColumns, spacing: 20) {
            ForEach(groups, id: \.name) { group in
                NavigationLink {
                    CollectionView(title: group.name, source: .ids(group.items.map(\.id)))
                } label: {
                    Tile(cover: group.items.first, title: group.name, count: group.items.count)
                }.buttonStyle(.plain)
            }
        }.task(id: photos.map(\.id)) {
            let task = Task.detached { [photos] in
                let calendar = Calendar.current
                let groups = Dictionary(grouping: photos) { item in
                    item.date.flatMap { calendar.dateInterval(of: .month, for: $0)?.start } ?? .distantPast
                }
                return groups.keys.sorted(by: >).compactMap { key -> (String, [Media])? in
                    guard let items = groups[key], let first = items.first else { return nil }
                    return (first.month, items)
                }
            }
            let result = await task.value
            if !Task.isCancelled { groups = result }
        }
    }
}

struct AlbumsView: View {
    @Environment(Library.self) private var library
    @State private var showNew = false
    @State private var search = ""
    private let smart: [Scope] = [.all, .recent, .favorites, .unfiled, .screenshots, .videos, .live]
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if search.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(smart) { scope in
                                NavigationLink {
                                    CollectionView(title: scope.rawValue, source: .scope(scope))
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: scope.symbol)
                                            .font(.title3).foregroundStyle(scope == .favorites ? Color.pink : .accentColor)
                                            .frame(width: 28)
                                        Text(scope.rawValue)
                                        Spacer()
                                        Text("\(library.matching(scope).count)").foregroundStyle(.secondary)
                                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                                    }.frame(minHeight: 49).contentShape(.rect)
                                }.buttonStyle(.plain)
                                if scope != smart.last { Divider().padding(.leading, 40) }
                            }
                        }
                        .padding(.horizontal, 16).padding(.vertical, 4)
                        .background(.background, in: .rect(cornerRadius: 24))
                    }

                    Text("我的相簿").font(.title2.bold())
                    let albums = library.albums.filter { search.isEmpty || $0.name.localizedStandardContains(search) }
                    if albums.isEmpty {
                        if search.isEmpty {
                            Button("创建第一个相簿") { showNew = true }.callToAction()
                        } else { ContentUnavailableView.search(text: search) }
                    } else {
                        LazyVGrid(columns: albumColumns, spacing: 20) {
                            ForEach(albums) { album in
                                let visible = album.members.subtracting(library.ledger.pending)
                                let id = album.cover.flatMap { visible.contains($0) ? $0 : nil } ?? visible.first
                                NavigationLink {
                                    CollectionView(title: album.name, source: .album(album.id))
                                } label: {
                                    Tile(cover: id.flatMap { library.index[$0] }, title: album.name, count: visible.count)
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }.padding(18).frame(maxWidth: 850).frame(maxWidth: .infinity)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("相簿")
            .searchable(text: $search, prompt: "搜索相簿")
            .toolbar {
                Button("新建相簿", systemImage: "plus") { showNew = true }
            }
            .modifier(CreateAlbum(visible: $showNew))
        }
    }
}

struct CollectionView: View {
    enum Source {
        case day(Media), album(String), scope(Scope), ids([String])
    }

    let title: String
    let source: Source
    @Environment(Library.self) private var library
    @State private var session: Session?
    @State private var viewer: Media?

    private var photos: [Media] {
        switch source {
        case let .day(item): return library.day(of: item)
        case let .scope(scope): return library.matching(scope)
        case let .album(id):
            guard let album = library.albums.first(where: { $0.id == id }) else { return [] }
            return library.available.filter { album.members.contains($0.id) }
        case let .ids(ids): return ids.compactMap { library.ledger.pending.contains($0) ? nil : library.index[$0] }
        }
    }

    var body: some View {
        let list = photos
        ScrollView {
            if list.isEmpty {
                ContentUnavailableView("这里还没有照片", systemImage: "photo.on.rectangle")
            } else {
                Button {
                    session = Session(title: title, ids: list.map(\.id))
                } label: {
                    Label("逐张整理 · \(list.count) 项", systemImage: "square.stack.3d.up")
                        .frame(maxWidth: .infinity)
                }.callToAction().padding()
                LazyVGrid(columns: photoColumns, spacing: 4) {
                    ForEach(list) { item in
                        Button {
                            let ids = list.map(\.id)
                            let start = ids.firstIndex(of: item.id) ?? 0
                            session = Session(title: title, ids: Array(ids[start...] + ids[..<start]))
                        } label: {
                            Thumbnail(item: item).squarePhoto(6)
                                .overlay(alignment: .bottomLeading) {
                                    if library.favorites.contains(item.id) {
                                        Image(systemName: "heart.fill").foregroundStyle(.white).shadow(radius: 3).padding(6)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(item.day) \(item.time)")
                        .contextMenu {
                            Button("全屏预览", systemImage: "arrow.up.left.and.arrow.down.right") { viewer = item }
                            Button("加入待删除", systemImage: "trash", role: .destructive) {
                                Task { await library.perform(.trash, on: item.id) }
                            }
                        }
                    }
                }.padding(.horizontal, 5)
            }
        }
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(item: $session) { DeckView(session: $0).modifier(FailureAlert()) }
        .fullScreenCover(item: $viewer) { Viewer(item: $0) }
    }
}

struct CompareView: View {
    let item: Media
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var alternate = 0
    @State private var viewer: Media?

    var body: some View {
        NavigationStack {
            let neighbors = library.neighbors(of: item)
            VStack(spacing: 12) {
                if neighbors.count > 1 {
                    Picker("相邻照片", selection: $alternate) {
                        Text("较早一张").tag(0)
                        Text("较晚一张").tag(1)
                    }.pickerStyle(.segmented)
                }
                if let other = neighbors.isEmpty ? nil : neighbors[min(alternate, neighbors.count - 1)] {
                    panel(item)
                    panel(other)
                } else {
                    ContentUnavailableView("没有相邻项目", systemImage: "photo.on.rectangle")
                }
            }.padding().navigationTitle("对比相邻照片").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { dismiss() } }
                .fullScreenCover(item: $viewer) { Viewer(item: $0) }
        }
    }

    private func panel(_ photo: Media) -> some View {
        VStack(spacing: 6) {
            Button { viewer = photo } label: {
                Picture(item: photo, pixels: 1600, fit: true, backdrop: true).clipShape(.rect(cornerRadius: 16))
            }.buttonStyle(.plain)
            HStack {
                Text("\(photo.day) \(photo.time)").font(.subheadline)
                Spacer()
                Button("待删除", systemImage: "trash", role: .destructive) {
                    Task { if await library.perform(.trash, on: photo.id) { dismiss() } }
                }.buttonStyle(.bordered).tint(.red).disabled(library.busy)
            }
        }
    }
}
