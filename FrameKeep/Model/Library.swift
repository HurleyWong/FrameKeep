import SwiftUI
import Photos

@Observable @MainActor
final class Library {
    enum Mode { case welcome, demo, system }
    enum Tab: Int, Hashable {
        case photos = 0
        case videos = 1
        case stats = 2
    }
    enum Action {
        case keep, trash, favorite(Bool)
    }
    private struct Change {
        let id: String
        let previous: Ledger.Mark
        let action: Action
        let packID: UUID?
        let packIndex: Int?
    }

    struct MergeImportSummary: Equatable {
        let deviceCount: Int
        let totalDeletedCount: Int
        let freedBytes: Int64
        let operationLogCount: Int
    }

    let cloudSync: CloudSyncManager

    private(set) var mode = Mode.welcome
    private(set) var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    private(set) var items: [Media] = []
    private(set) var index: [String: Media] = [:]
    private(set) var favorites: Set<String> = []
    private(set) var ledger = Ledger()
    private(set) var busy = false
    private(set) var loading = false

    // 3 random 10-photo album packs shown on the Photo home screen
    private(set) var photoPacks: [PhotoAlbumPack] = []
    private(set) var packsToken = UUID()

    var photoFilter: PhotoFilter = .all {
        didSet {
            if oldValue != photoFilter { generatePhotoPacks() }
        }
    }

    // Active short-video feed state (视频模块)
    private(set) var videoFeedIDs: [String] = []

    // Lazily cached file sizes (id -> bytes)
    private(set) var cachedSizes: [String: Int64] = [:]

    var error: String?
    var tab: Tab = .photos
    var canUndo: Bool { !changes.isEmpty && !busy }
    var demo: Bool { mode == .demo }
    var authorized: Bool { status == .authorized || status == .limited }

    // Computed collections
    var allPhotos: [Media] { items.filter { !$0.isVideo } }
    var allVideos: [Media] { items.filter { $0.isVideo } }
    var available: [Media] { items.filter { !ledger.pending.contains($0.id) } }
    var bin: [Media] { items.filter { ledger.pending.contains($0.id) } }
    var binPhotos: [Media] { bin.filter { !$0.isVideo } }
    var binVideos: [Media] { bin.filter { $0.isVideo } }

    var videoFeed: [Media] {
        videoFeedIDs.compactMap { id in
            guard !ledger.pending.contains(id) else { return nil }
            return index[id]
        }
    }

    // Sort & preference proxies persisted in Ledger
    var photoSort: PhotoSortOrder {
        get { ledger.photoSort }
        set {
            guard ledger.photoSort != newValue else { return }
            ledger.photoSort = newValue
            let now = Date.now.timeIntervalSince1970
            ledger.preferencesUpdatedAt = now
            ledger.updatedAt = max(ledger.updatedAt, now)
            persist()
            generatePhotoPacks()
        }
    }

    var videoSort: VideoSortOrder {
        get { ledger.videoSort }
        set {
            guard ledger.videoSort != newValue else { return }
            ledger.videoSort = newValue
            let now = Date.now.timeIntervalSince1970
            ledger.preferencesUpdatedAt = now
            ledger.updatedAt = max(ledger.updatedAt, now)
            persist()
            rebuildVideoFeed()
        }
    }

    var batchSize: Int {
        get { ledger.batchSize }
        set {
            let clamped = max(1, min(100, newValue))
            guard ledger.batchSize != clamped else { return }
            ledger.batchSize = clamped
            let now = Date.now.timeIntervalSince1970
            ledger.preferencesUpdatedAt = now
            ledger.updatedAt = max(ledger.updatedAt, now)
            persist()
            generatePhotoPacks()
        }
    }

    // Statistics
    var reviewedCount: Int { ledger.reviewed.filter { index[$0] != nil }.count }
    var reviewedPhotoCount: Int {
        allPhotos.filter { ledger.reviewed.contains($0.id) }.count
    }
    var reviewedVideoCount: Int {
        allVideos.filter { ledger.reviewed.contains($0.id) }.count
    }
    var unreviewedPhotoCount: Int {
        matchingPhotos(photoFilter).filter { !ledger.kept.contains($0.id) }.count
    }
    var totalTouchedCount: Int {
        reviewedCount + ledger.totalDeletedCount
    }

    private var changes: [Change] = []
    @ObservationIgnored private var localToSyncKey: [String: String] = [:]
    @ObservationIgnored private var syncKeyToLocalIDs: [String: [String]] = [:]
    @ObservationIgnored private var fingerprintToLocalIDs: [String: [String]] = [:]
    @ObservationIgnored private var cloudKeyTask: Task<Void, Never>?
    @ObservationIgnored private var observer: PhotoObserver?
    @ObservationIgnored private var fetch: Task<Snapshot, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var needsReload = false
    @ObservationIgnored private let file: URL

    init(
        file: URL = URL.applicationSupportDirectory.appending(path: "review-v1.json"),
        cloudSync: CloudSyncManager? = nil
    ) {
        self.file = file
        self.cloudSync = cloudSync ?? CloudSyncManager()
        self.cloudSync.onRemoteLedgerReceived = { [weak self] remote in
            self?.mergeRemoteLedger(remote)
        }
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
                do { ledger = try CloudPayloadCodec.decodeJSON(Data(contentsOf: file)) }
                catch { self.error = "无法读取上次的整理进度。" }
            }
            ledger.touchDevice(
                deviceID: cloudSync.device.id,
                deviceName: cloudSync.device.name,
                platform: cloudSync.device.platform
            )
            let listener = PhotoObserver { [weak self] in
                Task { @MainActor in await self?.reload() }
            }
            observer = listener
            PHPhotoLibrary.shared().register(listener)
            cloudSync.startObserversIfCapable()
        }
        await reload()
        await syncCloud(forcePull: true)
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
        ledger.touchDevice(
            deviceID: cloudSync.device.id,
            deviceName: cloudSync.device.name,
            platform: cloudSync.device.platform
        )
        apply(.samples(), initial: true)
    }

    private func reset() {
        generation += 1
        fetch?.cancel()
        cloudKeyTask?.cancel()
        cloudKeyTask = nil
        observer = nil
        loading = false
        needsReload = false
        tab = .photos
        photoFilter = .all
        photoPacks = []
        videoFeedIDs = []
        cachedSizes = [:]
        localToSyncKey = [:]
        syncKeyToLocalIDs = [:]
        fingerprintToLocalIDs = [:]
        changes.removeAll()
        ledger = Ledger()
        apply(Snapshot(), initial: true)
    }

    private func apply(_ data: Snapshot, initial: Bool) {
        items = data.items
        index = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        favorites = data.favorites
        for item in items where item.asset == nil && item.demoSize > 0 {
            cachedSizes[item.id] = item.demoSize
        }
        changes.removeAll { index[$0.id] == nil }

        rebuildFingerprintMaps(for: items)
        materializeRemoteItemRecords()

        // Keep existing packs stable across incremental PhotoKit reloads (e.g. favoriting)
        for i in photoPacks.indices {
            photoPacks[i].itemIDs.removeAll { index[$0] == nil || ledger.pending.contains($0) }
            photoPacks[i].deletedIDs.removeAll { index[$0] == nil || !ledger.pending.contains($0) }
        }
        photoPacks.removeAll { $0.itemIDs.isEmpty && $0.deletedIDs.isEmpty }

        if initial || photoPacks.isEmpty {
            generatePhotoPacks()
        }

        if initial || videoFeedIDs.isEmpty {
            rebuildVideoFeed()
        } else {
            let validVideos = Set(allVideos.filter { !ledger.pending.contains($0.id) }.map(\.id))
            videoFeedIDs.removeAll { !validVideos.contains($0) }
            let existing = Set(videoFeedIDs)
            let newlyAdded = allVideos.filter { validVideos.contains($0.id) && !existing.contains($0.id) }.map(\.id)
            videoFeedIDs.append(contentsOf: newlyAdded)
        }

        if mode == .system && !items.isEmpty {
            resolveCloudIdentifiersAsync(for: items)
        }
    }

    private func rebuildFingerprintMaps(for mediaList: [Media]) {
        fingerprintToLocalIDs.removeAll(keepingCapacity: true)
        syncKeyToLocalIDs.removeAll(keepingCapacity: true)

        for item in mediaList {
            let fp = item.contentFingerprint
            fingerprintToLocalIDs[fp, default: []].append(item.id)
            let existingKey = localToSyncKey[item.id] ?? fp
            localToSyncKey[item.id] = existingKey
            syncKeyToLocalIDs[existingKey, default: []].append(item.id)
        }
    }

    private func resolveCloudIdentifiersAsync(for mediaList: [Media]) {
        cloudKeyTask?.cancel()
        let snapshotItems = mediaList
        cloudKeyTask = Task.detached(priority: .utility) {
            let resolved = PhotoService.resolveCloudKeys(for: snapshotItems)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                for (localID, cloudKey) in resolved {
                    self.localToSyncKey[localID] = cloudKey
                }
                self.syncKeyToLocalIDs.removeAll(keepingCapacity: true)
                for (localID, syncKey) in self.localToSyncKey where self.index[localID] != nil {
                    self.syncKeyToLocalIDs[syncKey, default: []].append(localID)
                }
                if self.materializeRemoteItemRecords() {
                    self.persist(pushToCloud: false)
                }
            }
        }
    }

    private func syncKey(for localID: String) -> String {
        if let mapped = localToSyncKey[localID] { return mapped }
        if let item = index[localID] { return item.contentFingerprint }
        return localID
    }

    @discardableResult
    private func materializeRemoteItemRecords() -> Bool {
        guard !ledger.itemRecords.isEmpty, !index.isEmpty else { return false }
        var changed = false

        for (key, record) in ledger.itemRecords {
            let matchedLocalIDs: [String] = {
                if let direct = syncKeyToLocalIDs[key], !direct.isEmpty { return direct }
                if let fpMatch = fingerprintToLocalIDs[key], !fpMatch.isEmpty { return fpMatch }
                if index[key] != nil { return [key] }
                return []
            }()
            guard !matchedLocalIDs.isEmpty else { continue }

            for localID in matchedLocalIDs {
                switch record.state {
                case .kept:
                    if record.updatedAt >= ledger.resetEpoch {
                        if ledger.kept.insert(localID).inserted { changed = true }
                        if ledger.pending.remove(localID) != nil { changed = true }
                    }
                case .pending:
                    if ledger.pending.insert(localID).inserted { changed = true }
                case .restored:
                    if ledger.pending.remove(localID) != nil { changed = true }
                case .deleted:
                    if ledger.pending.remove(localID) != nil { changed = true }
                    if ledger.kept.remove(localID) != nil { changed = true }
                }
            }
        }
        return changed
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
        apply(snapshot, initial: items.isEmpty)
    }

    private func persist(pushToCloud: Bool = true) {
        guard mode == .system else { return }
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try CloudPayloadCodec.encodeJSON(ledger).write(to: file, options: PlatformSystem.fileWriteOptions)
        } catch {
            self.error = "进度保存失败，请检查可用存储空间。"
        }
        if pushToCloud {
            cloudSync.schedulePush(ledger: ledger)
        }
    }

    // MARK: - iCloud Sync & Manual iCloud Drive File Merge

    func syncCloud(forcePull: Bool = true) async {
        guard mode == .system else {
            if demo { cloudSync.markManualFileSynced() }
            return
        }
        guard let merged = await cloudSync.sync(localLedger: ledger, forcePull: forcePull) else { return }
        applyMergedLedger(merged, pushBack: false)
    }

    func flushCloudSyncIfNeeded() async {
        guard mode == .system, cloudSync.isEnabled, cloudSync.capabilities.hasAnyAutomaticTransport else { return }
        if let merged = await cloudSync.sync(localLedger: ledger, forcePull: false) {
            applyMergedLedger(merged, pushBack: false)
        }
    }

    func mergeRemoteLedger(_ remote: Ledger) {
        let merged = ledger.merged(with: remote)
        applyMergedLedger(merged, pushBack: false)
    }

    func exportSyncDocument() -> FrameKeepSyncDocument {
        ledger.touchDevice(
            deviceID: cloudSync.device.id,
            deviceName: cloudSync.device.name,
            platform: cloudSync.device.platform
        )
        return FrameKeepSyncDocument(ledger: ledger)
    }

    @discardableResult
    func importAndMergeSyncData(_ data: Data) throws -> MergeImportSummary {
        let remote = try CloudPayloadCodec.decodeCompressedOrJSON(data)
        let merged = ledger.merged(with: remote)
        applyMergedLedger(merged, pushBack: true)
        cloudSync.markManualFileSynced()
        return MergeImportSummary(
            deviceCount: ledger.deviceStats.count,
            totalDeletedCount: ledger.totalDeletedCount,
            freedBytes: ledger.freedBytes,
            operationLogCount: ledger.operationLogs.count
        )
    }

    private func applyMergedLedger(_ merged: Ledger, pushBack: Bool) {
        let previousPhotoSort = ledger.photoSort
        let previousVideoSort = ledger.videoSort
        let previousBatchSize = ledger.batchSize
        let previousPending = ledger.pending

        ledger = merged
        ledger.touchDevice(
            deviceID: cloudSync.device.id,
            deviceName: cloudSync.device.name,
            platform: cloudSync.device.platform
        )
        let localItemsChanged = materializeRemoteItemRecords()

        // Remove newly pending items from active packs & video feed
        if ledger.pending != previousPending || localItemsChanged {
            for i in photoPacks.indices {
                photoPacks[i].itemIDs.removeAll { ledger.pending.contains($0) }
                photoPacks[i].deletedIDs.removeAll { !ledger.pending.contains($0) }
            }
            photoPacks.removeAll { $0.itemIDs.isEmpty && $0.deletedIDs.isEmpty }
            if photoPacks.isEmpty && !items.isEmpty {
                generatePhotoPacks()
            }
            rebuildVideoFeed()
        } else {
            if ledger.photoSort != previousPhotoSort || ledger.batchSize != previousBatchSize {
                generatePhotoPacks()
            }
            if ledger.videoSort != previousVideoSort {
                rebuildVideoFeed()
            }
        }

        persist(pushToCloud: pushBack)
    }

    func matchingPhotos(_ filter: PhotoFilter) -> [Media] {
        let start = filter == .recent ? PhotoFilter.recentStart : .distantPast
        return items.filter {
            !ledger.pending.contains($0.id) && filter.matches($0, favorites: favorites, since: start)
        }
    }

    // MARK: - 3 Random 10-Photo Album Packs (照片模块)

    func pack(for id: UUID) -> PhotoAlbumPack? {
        photoPacks.first { $0.id == id }
    }

    func items(in packID: UUID) -> [Media] {
        guard let pack = pack(for: packID) else { return [] }
        return pack.itemIDs.compactMap { id in
            guard !ledger.pending.contains(id) else { return nil }
            return index[id]
        }
    }

    func deletedItems(in packID: UUID) -> [Media] {
        guard let pack = pack(for: packID) else { return [] }
        return pack.deletedIDs.compactMap { id in
            guard ledger.pending.contains(id) else { return nil }
            return index[id]
        }
    }

    func generatePhotoPacks(allowRevisit: Bool = false) {
        let poolAll = matchingPhotos(photoFilter)
        var pool = poolAll.filter { !ledger.kept.contains($0.id) }
        if pool.isEmpty && allowRevisit {
            pool = poolAll
        }

        guard !pool.isEmpty else {
            photoPacks = []
            packsToken = UUID()
            return
        }

        let perPack = max(1, batchSize)
        let desiredPacks = min(3, pool.count)
        var built: [PhotoAlbumPack] = []

        switch photoSort {
        case .random:
            built = buildPacks(from: pool.shuffled(), count: desiredPacks, perPack: perPack, shuffleFill: true)
        case .newestFirst:
            built = buildPacks(from: pool, count: desiredPacks, perPack: perPack, shuffleFill: false)
        case .oldestFirst:
            built = buildPacks(from: Array(pool.reversed()), count: desiredPacks, perPack: perPack, shuffleFill: false)
        case .largestFirst:
            let sorted = pool.sorted { lhs, rhs in
                if lhs.pixelCount != rhs.pixelCount { return lhs.pixelCount > rhs.pixelCount }
                return (lhs.date ?? .distantPast) > (rhs.date ?? .distantPast)
            }
            built = buildPacks(from: sorted, count: desiredPacks, perPack: perPack, shuffleFill: false)
        case .randomMonth:
            let grouped = Dictionary(grouping: pool) { $0.month }
            let chosenMonths = Array(grouped.keys.shuffled().prefix(desiredPacks))
            for month in chosenMonths {
                if let monthItems = grouped[month] {
                    let chosen = Array(monthItems.shuffled().prefix(perPack))
                    built.append(PhotoAlbumPack(itemIDs: chosen.map(\.id), subtitle: month))
                }
            }
            if built.count < desiredPacks {
                let usedCovers = Set(built.compactMap { $0.itemIDs.first })
                let extraCandidates = pool.shuffled().filter { !usedCovers.contains($0.id) }
                let needed = desiredPacks - built.count
                built.append(contentsOf: buildPacks(from: extraCandidates, count: min(needed, extraCandidates.count), perPack: perPack, shuffleFill: true))
            }
        }

        photoPacks = built
        packsToken = UUID()
    }

    private func buildPacks(from ordered: [Media], count: Int, perPack: Int, shuffleFill: Bool) -> [PhotoAlbumPack] {
        guard !ordered.isEmpty, count > 0 else { return [] }
        let targetSize = min(perPack, ordered.count)

        // When enough photos exist, slice 3 completely disjoint packs
        if ordered.count >= count * targetSize {
            return (0..<count).map { idx in
                let start = idx * targetSize
                let slice = Array(ordered[start..<(start + targetSize)])
                return PhotoAlbumPack(itemIDs: slice.map(\.id), subtitle: slice.first?.month)
            }
        }

        // Smaller pool (e.g. demo mode or near library completion): guarantee distinct covers for each pack
        var result: [PhotoAlbumPack] = []
        let covers = Array(ordered.prefix(count))
        for (idx, cover) in covers.enumerated() {
            var remaining = ordered.filter { $0.id != cover.id }
            if shuffleFill {
                remaining.shuffle()
            } else if !remaining.isEmpty {
                let shift = (idx * max(1, remaining.count / max(1, count))) % remaining.count
                remaining = Array(remaining[shift...] + remaining[..<shift])
            }
            let picked = [cover] + Array(remaining.prefix(max(0, targetSize - 1)))
            result.append(PhotoAlbumPack(itemIDs: picked.map(\.id), subtitle: cover.month))
        }
        return result
    }

    @discardableResult
    func completePack(_ packID: UUID, replaceWithNext: Bool = false) -> UUID? {
        if let idx = photoPacks.firstIndex(where: { $0.id == packID }) {
            let keptIDs = photoPacks[idx].itemIDs.filter { index[$0] != nil && !ledger.pending.contains($0) }
            if !keptIDs.isEmpty || !photoPacks[idx].deletedIDs.isEmpty {
                let now = Date.now
                let ts = now.timeIntervalSince1970
                ledger.kept.formUnion(keptIDs)
                for id in keptIDs {
                    ledger.recordItemState(syncKey(for: id), state: .kept, at: ts)
                }
                ledger.recordDeviceDelta(
                    deviceID: cloudSync.device.id,
                    deviceName: cloudSync.device.name,
                    platform: cloudSync.device.platform,
                    completedGroups: 1,
                    at: now
                )
                ledger.appendLog(OperationLogEntry(
                    timestamp: now,
                    deviceID: cloudSync.device.id,
                    deviceName: cloudSync.device.name,
                    kind: .completeGroup,
                    itemCount: keptIDs.count,
                    detail: "保留 \(keptIDs.count) 张照片"
                ))
                persist()
            }
        }
        generatePhotoPacks(allowRevisit: false)
        return replaceWithNext ? photoPacks.first?.id : nil
    }

    // MARK: - Short-Video Feed Engine (视频模块)

    func rebuildVideoFeed() {
        let availableVideos = allVideos.filter { !ledger.pending.contains($0.id) }
        switch videoSort {
        case .random:
            videoFeedIDs = availableVideos.shuffled().map(\.id)
        case .newestFirst:
            videoFeedIDs = availableVideos.map(\.id)
        case .oldestFirst:
            videoFeedIDs = Array(availableVideos.reversed()).map(\.id)
        case .longestFirst:
            videoFeedIDs = availableVideos.sorted { lhs, rhs in
                if lhs.durationSeconds != rhs.durationSeconds { return lhs.durationSeconds > rhs.durationSeconds }
                return (lhs.date ?? .distantPast) > (rhs.date ?? .distantPast)
            }.map(\.id)
        }
    }

    func markVideoViewed(_ id: String) {
        guard index[id] != nil, !ledger.pending.contains(id), !ledger.kept.contains(id) else { return }
        ledger.kept.insert(id)
        ledger.recordItemState(syncKey(for: id), state: .kept)
        persist()
    }

    // MARK: - Day Lookup ("回到那天")

    func day(of item: Media) -> [Media] {
        guard let date = item.date else { return [item] }
        return available.filter { other in
            other.date.map { Calendar.current.isDate($0, inSameDayAs: date) } ?? false
        }
    }

    // MARK: - File Size Helpers

    func loadFileSize(for item: Media) async -> Int64 {
        if let existing = cachedSizes[item.id] { return existing }
        if let asset = item.asset {
            let size = await Task.detached(priority: .utility) {
                PhotoService.fileSize(for: asset)
            }.value
            cachedSizes[item.id] = size
            return size
        }
        return item.demoSize
    }

    func totalSize(for list: [Media]) async -> Int64 {
        var total: Int64 = 0
        var missing: [(String, PHAsset)] = []
        for item in list {
            if let cached = cachedSizes[item.id] {
                total += cached
            } else if let asset = item.asset {
                missing.append((item.id, asset))
            } else {
                total += item.demoSize
            }
        }
        if !missing.isEmpty {
            let computed = await Task.detached(priority: .utility) {
                missing.map { ($0.0, PhotoService.fileSize(for: $0.1)) }
            }.value
            for (id, size) in computed {
                cachedSizes[id] = size
                total += size
            }
        }
        return total
    }

    // MARK: - Mutations & Undo

    private func finish() {
        busy = false
        if needsReload {
            needsReload = false
            Task { await reload() }
        }
    }

    @discardableResult
    func perform(_ action: Action, on id: String, inPack packID: UUID? = nil) async -> Bool {
        guard !busy, index[id] != nil, !ledger.pending.contains(id) else { return false }
        busy = true
        defer { finish() }

        let targetPackIdx = packID.flatMap { pid in photoPacks.firstIndex { $0.id == pid } }
        let existingItemIdx = targetPackIdx.flatMap { photoPacks[$0].itemIDs.firstIndex(of: id) }
        let change = Change(id: id, previous: ledger[id], action: action, packID: packID, packIndex: existingItemIdx)

        do {
            let now = Date.now
            let ts = now.timeIntervalSince1970
            let media = index[id]
            switch action {
            case .keep:
                ledger.kept.insert(id)
                ledger.recordItemState(syncKey(for: id), state: .kept, at: ts)
            case .trash:
                ledger.pending.insert(id)
                ledger.recordItemState(syncKey(for: id), state: .pending, at: ts)
                ledger.appendLog(OperationLogEntry(
                    timestamp: now,
                    deviceID: cloudSync.device.id,
                    deviceName: cloudSync.device.name,
                    kind: .stageTrash,
                    itemCount: 1,
                    detail: (media?.isVideo == true) ? "视频移入待删除" : "照片移入待删除"
                ))
                for i in photoPacks.indices {
                    if photoPacks[i].itemIDs.contains(id) {
                        photoPacks[i].itemIDs.removeAll { $0 == id }
                        if photoPacks[i].id == packID && !photoPacks[i].deletedIDs.contains(id) {
                            photoPacks[i].deletedIDs.append(id)
                        }
                    }
                }
                videoFeedIDs.removeAll { $0 == id }
            case let .favorite(value):
                guard favorites.contains(id) != value else { return false }
                if !demo { try await PhotoService.changeFavorite(id, to: value) }
                if value {
                    favorites.insert(id)
                    ledger.appendLog(OperationLogEntry(
                        timestamp: now,
                        deviceID: cloudSync.device.id,
                        deviceName: cloudSync.device.name,
                        kind: .favorite,
                        itemCount: 1,
                        detail: (media?.isVideo == true) ? "喜欢了一个视频" : "喜欢了一张照片"
                    ))
                } else {
                    favorites.remove(id)
                }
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
            case .keep:
                break
            case .trash:
                if let pid = last.packID, let pIdx = photoPacks.firstIndex(where: { $0.id == pid }) {
                    photoPacks[pIdx].deletedIDs.removeAll { $0 == last.id }
                    if !photoPacks[pIdx].itemIDs.contains(last.id) {
                        let insertPos = min(last.packIndex ?? photoPacks[pIdx].itemIDs.count, photoPacks[pIdx].itemIDs.count)
                        photoPacks[pIdx].itemIDs.insert(last.id, at: insertPos)
                    }
                }
                if let item = index[last.id], item.isVideo, !videoFeedIDs.contains(last.id) {
                    videoFeedIDs.insert(last.id, at: 0)
                }
            case let .favorite(value):
                if !demo { try await PhotoService.changeFavorite(last.id, to: !value) }
                if value { favorites.remove(last.id) } else { favorites.insert(last.id) }
            }
            ledger[last.id] = last.previous
            let ts = Date.now.timeIntervalSince1970
            if last.previous.pending {
                ledger.recordItemState(syncKey(for: last.id), state: .pending, at: ts)
            } else if last.previous.kept {
                ledger.recordItemState(syncKey(for: last.id), state: .kept, at: ts)
            } else {
                ledger.recordItemState(syncKey(for: last.id), state: .restored, at: ts)
            }
            changes.removeLast()
            persist()
            return last.id
        } catch {
            self.error = error.localizedDescription
            needsReload = true
            return nil
        }
    }

    func restore(_ ids: Set<String>) {
        guard !busy, !ids.isEmpty else { return }
        let now = Date.now
        let ts = now.timeIntervalSince1970
        ledger.pending.subtract(ids)
        changes.removeAll { ids.contains($0.id) }
        for id in ids {
            ledger.recordItemState(syncKey(for: id), state: .restored, at: ts)
            for i in photoPacks.indices where photoPacks[i].deletedIDs.contains(id) {
                photoPacks[i].deletedIDs.removeAll { $0 == id }
                if index[id] != nil && !photoPacks[i].itemIDs.contains(id) {
                    photoPacks[i].itemIDs.append(id)
                }
            }
            if let item = index[id], item.isVideo, !videoFeedIDs.contains(id) {
                videoFeedIDs.insert(id, at: 0)
            }
        }
        ledger.appendLog(OperationLogEntry(
            timestamp: now,
            deviceID: cloudSync.device.id,
            deviceName: cloudSync.device.name,
            kind: .restore,
            itemCount: ids.count,
            detail: "从待删除恢复 \(ids.count) 项"
        ))
        persist()
    }

    func resetProgress() {
        guard !busy else { return }
        let now = Date.now
        let ts = now.timeIntervalSince1970
        ledger.kept.removeAll()
        ledger.resetEpoch = ts
        ledger.itemRecords = ledger.itemRecords.filter { $0.value.state != .kept }
        ledger.appendLog(OperationLogEntry(
            timestamp: now,
            deviceID: cloudSync.device.id,
            deviceName: cloudSync.device.name,
            kind: .resetProgress,
            itemCount: 0,
            detail: "重置全部已浏览记录"
        ))
        changes.removeAll()
        persist()
        generatePhotoPacks()
    }

    var needsFirstDeletionPrompt: Bool {
        !ledger.hasConfirmedDeletionOnce
    }

    func markFirstDeletionConfirmed() {
        guard !ledger.hasConfirmedDeletionOnce else { return }
        ledger.hasConfirmedDeletionOnce = true
        ledger.updatedAt = max(ledger.updatedAt, Date.now.timeIntervalSince1970)
        persist()
    }

    func commitDeletion(_ selection: Set<String>) async {
        let ids = ledger.confirmed(selection, accessible: Set(index.keys))
        guard !busy, !ids.isEmpty, ids == selection else { return }
        busy = true
        defer { finish() }

        let targetMedia = ids.compactMap { index[$0] }
        let photoCount = targetMedia.filter { !$0.isVideo }.count
        let videoCount = targetMedia.filter { $0.isVideo }.count
        let bytesToFree = await totalSize(for: targetMedia)
        let deletedKeys = ids.map { syncKey(for: $0) }

        do {
            if !demo { try await PhotoService.delete(ids) }
            let now = Date.now
            let ts = now.timeIntervalSince1970
            ledger.hasConfirmedDeletionOnce = true
            ledger.forget(ids)
            for key in deletedKeys {
                ledger.recordItemState(key, state: .deleted, at: ts)
            }
            ledger.recordDeviceDelta(
                deviceID: cloudSync.device.id,
                deviceName: cloudSync.device.name,
                platform: cloudSync.device.platform,
                deletedPhotos: photoCount,
                deletedVideos: videoCount,
                freedBytes: bytesToFree,
                at: now
            )
            var parts: [String] = []
            if photoCount > 0 { parts.append("\(photoCount) 张照片") }
            if videoCount > 0 { parts.append("\(videoCount) 个视频") }
            ledger.appendLog(OperationLogEntry(
                timestamp: now,
                deviceID: cloudSync.device.id,
                deviceName: cloudSync.device.name,
                kind: .commitDelete,
                itemCount: ids.count,
                freedBytes: bytesToFree,
                detail: parts.isEmpty ? "清理 \(ids.count) 项" : "清理 \(parts.joined(separator: " · "))"
            ))
            changes.removeAll { ids.contains($0.id) }
            for i in photoPacks.indices {
                photoPacks[i].itemIDs.removeAll { ids.contains($0) }
                photoPacks[i].deletedIDs.removeAll { ids.contains($0) }
            }
            videoFeedIDs.removeAll { ids.contains($0) }
            items.removeAll { ids.contains($0.id) }
            for id in ids {
                index.removeValue(forKey: id)
                cachedSizes.removeValue(forKey: id)
                localToSyncKey.removeValue(forKey: id)
            }
            favorites.subtract(ids)
            persist()
        } catch {
            if let phError = error as? PHPhotosError, phError.code == .userCancelled {
                return
            }
            if (error as NSError).domain == PHPhotosErrorDomain && (error as NSError).code == PHPhotosError.userCancelled.rawValue {
                return
            }
            self.error = "删除未完成，项目仍保留在待删除清单中。\n\(error.localizedDescription)"
            needsReload = true
        }
    }
}
