import SwiftUI
import Photos

@Observable @MainActor
final class Library {
    enum Mode { case welcome, demo, system }
    enum Action {
        case keep, trash, favorite(Bool), file(String)
    }
    private struct Change {
        let id: String
        let previous: Ledger.Mark
        let action: Action
    }

    private(set) var mode = Mode.welcome
    private(set) var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    private(set) var items: [Media] = []
    private(set) var index: [String: Media] = [:]
    private(set) var albums: [Album] = []
    private(set) var favorites: Set<String> = []
    private(set) var filed: Set<String> = []
    private(set) var ledger = Ledger()
    private(set) var busy = false
    private(set) var loading = false
    var error: String?
    var tab = 0
    var scope = Scope.all
    var oldestFirst = false
    var canUndo: Bool { !changes.isEmpty && !busy }
    var demo: Bool { mode == .demo }
    var authorized: Bool { status == .authorized || status == .limited }
    var available: [Media] { items.filter { !ledger.pending.contains($0.id) } }
    var bin: [Media] { items.filter { ledger.pending.contains($0.id) } }
    var reviewedCount: Int { ledger.reviewed.filter { index[$0] != nil }.count }
    private var changes: [Change] = []
    @ObservationIgnored private var observer: PhotoObserver?
    @ObservationIgnored private var fetch: Task<Snapshot, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var needsReload = false
    @ObservationIgnored private let file: URL

    init(file: URL = URL.applicationSupportDirectory.appending(path: "review-v1.json")) {
        self.file = file
    }

    func start() async {
        status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if mode == .demo { return }
        guard authorized else {
            if mode == .system { reset(); mode = .welcome }
            return
        }
        if mode != .system {
            reset()
            mode = .system
            if FileManager.default.fileExists(atPath: file.path) {
                do { ledger = try JSONDecoder().decode(Ledger.self, from: Data(contentsOf: file)) }
                catch { self.error = "无法读取上次的整理进度。" }
            }
            let listener = PhotoObserver { [weak self] in
                Task { @MainActor in await self?.reload() }
            }
            observer = listener
            PHPhotoLibrary.shared().register(listener)
        }
        await reload()
    }

    func connect() async {
        guard !busy else { return }
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        guard authorized else { return }
        if demo { mode = .welcome }
        await start()
    }

    func showDemo() {
        guard !busy else { return }
        reset()
        mode = .demo
        apply(.samples())
    }

    private func reset() {
        generation += 1
        fetch?.cancel()
        observer = nil
        loading = false
        needsReload = false
        tab = 0
        scope = .all
        oldestFirst = false
        changes.removeAll()
        ledger = Ledger()
        apply(Snapshot())
    }

    private func apply(_ data: Snapshot) {
        items = data.items
        index = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        favorites = data.favorites
        albums = data.albums
        filed = albums.reduce(into: Set<String>()) { $0.formUnion($1.members) }
        changes.removeAll { index[$0.id] == nil }
    }

    func reload() async {
        guard mode == .system else { return }
        if busy { needsReload = true; return }
        status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard authorized else { reset(); mode = .welcome; return }
        generation += 1
        let version = generation
        fetch?.cancel()
        loading = true
        let job = Task.detached(priority: .userInitiated) { PhotoService.read() }
        fetch = job
        let snapshot = await job.value
        guard generation == version else { return }
        loading = false
        if busy { needsReload = true; return }
        apply(snapshot)
    }

    private func persist() {
        guard mode == .system else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try JSONEncoder().encode(ledger).write(to: file, options: [.atomic, .completeFileProtection])
        } catch { self.error = "进度保存失败，请检查可用存储空间。" }
    }

    func matching(_ filter: Scope) -> [Media] {
        let start = filter == .recent ? Scope.recentStart : .distantPast
        return items.filter {
            !ledger.pending.contains($0.id) && filter.matches($0, favorites: favorites, filed: filed, since: start)
        }
    }

    func day(of item: Media) -> [Media] {
        guard let date = item.date else { return [item] }
        return available.filter { other in
            other.date.map { Calendar.current.isDate($0, inSameDayAs: date) } ?? false
        }
    }

    func neighbors(of item: Media) -> [Media] {
        let pool = available
        guard let position = pool.firstIndex(where: { $0.id == item.id }) else { return [] }
        return [position + 1, position - 1].compactMap { pool.indices.contains($0) ? pool[$0] : nil }
    }

    private func finish() {
        busy = false
        if needsReload {
            needsReload = false
            Task { await reload() }
        }
    }

    private func changeAlbum(_ albumID: String, id: String, add: Bool) async throws {
        guard let i = albums.firstIndex(where: { $0.id == albumID }) else { throw LibraryIssue.changed }
        if !demo { try await PhotoService.membership(id, in: albums[i], add: add) }
        if add {
            albums[i].members.insert(id)
            albums[i].cover = id
            filed.insert(id)
        } else {
            albums[i].members.remove(id)
            albums[i].cover = albums[i].members.first
            if !albums.contains(where: { $0.members.contains(id) }) { filed.remove(id) }
        }
    }

    @discardableResult
    func perform(_ action: Action, on id: String) async -> Bool {
        guard !busy, index[id] != nil, !ledger.pending.contains(id) else { return false }
        busy = true
        defer { finish() }
        let change = Change(id: id, previous: ledger[id], action: action)
        do {
            switch action {
            case .keep: ledger.kept.insert(id)
            case .trash: ledger.pending.insert(id)
            case let .favorite(value):
                guard favorites.contains(id) != value else { return false }
                if !demo { try await PhotoService.changeFavorite(id, to: value) }
                if value { favorites.insert(id) } else { favorites.remove(id) }
            case let .file(albumID):
                guard let album = albums.first(where: { $0.id == albumID }), !album.members.contains(id)
                else { return false }
                try await changeAlbum(albumID, id: id, add: true)
                ledger.kept.insert(id)
            }
            changes.append(change)
            if changes.count > 100 { changes.removeFirst() }
            persist()
            return true
        } catch {
            self.error = error.localizedDescription
            needsReload = true
            return false
        }
    }

    @discardableResult
    func undo() async -> String? {
        guard let last = changes.last, !busy else { return nil }
        busy = true
        defer { finish() }
        do {
            switch last.action {
            case .keep, .trash: break
            case let .favorite(value):
                if !demo { try await PhotoService.changeFavorite(last.id, to: !value) }
                if value { favorites.remove(last.id) } else { favorites.insert(last.id) }
            case let .file(albumID): try await changeAlbum(albumID, id: last.id, add: false)
            }
            ledger[last.id] = last.previous
            changes.removeLast()
            persist()
            return last.id
        } catch {
            self.error = error.localizedDescription
            needsReload = true
            return nil
        }
    }

    func create(_ title: String) async {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !name.isEmpty else { return }
        busy = true
        defer { finish() }
        if demo {
            albums.insert(Album(id: UUID().uuidString, name: name, members: []), at: 0)
        } else {
            do { try await PhotoService.create(name); needsReload = true }
            catch { self.error = error.localizedDescription }
        }
    }

    func restore(_ ids: Set<String>) {
        guard !busy else { return }
        ledger.pending.subtract(ids)
        changes.removeAll { ids.contains($0.id) }
        persist()
    }

    func resetProgress() {
        guard !busy else { return }
        ledger.kept.removeAll()
        changes.removeAll()
        persist()
    }

    func commitDeletion(_ selection: Set<String>) async {
        let ids = ledger.confirmed(selection, accessible: Set(index.keys))
        guard !busy, !ids.isEmpty, ids == selection else { return }
        busy = true
        defer { finish() }
        do {
            if !demo { try await PhotoService.delete(ids) }
            ledger.forget(ids)
            changes.removeAll { ids.contains($0.id) }
            items.removeAll { ids.contains($0.id) }
            for id in ids { index.removeValue(forKey: id) }
            favorites.subtract(ids)
            filed.subtract(ids)
            for i in albums.indices {
                albums[i].members.subtract(ids)
                if let cover = albums[i].cover, ids.contains(cover) { albums[i].cover = albums[i].members.first }
            }
            persist()
        } catch {
            self.error = "删除未完成，项目仍保留在待删除清单中。\n\(error.localizedDescription)"
            needsReload = true
        }
    }
}
