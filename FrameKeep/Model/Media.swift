import Foundation
import Photos
import CoreGraphics
import CoreLocation

struct Media: Identifiable, Hashable {
    let id: String
    let date: Date?
    let asset: PHAsset?
    let demoVideo: Bool
    let demoAnimated: Bool
    let demoSize: Int64
    let demoDuration: TimeInterval
    let demoLocation: CLLocation?
    let demoPlaceName: String?

    init(
        id: String,
        date: Date?,
        asset: PHAsset?,
        demoVideo: Bool = false,
        demoAnimated: Bool = false,
        demoSize: Int64 = 0,
        demoDuration: TimeInterval = 0,
        demoLocation: CLLocation? = nil,
        demoPlaceName: String? = nil
    ) {
        self.id = id
        self.date = date
        self.asset = asset
        self.demoVideo = demoVideo
        self.demoAnimated = demoAnimated
        self.demoSize = demoSize
        self.demoDuration = demoDuration
        self.demoLocation = demoLocation
        self.demoPlaceName = demoPlaceName
    }

    var isVideo: Bool { demoVideo || asset?.mediaType == .video }
    var isScreenshot: Bool { asset?.mediaSubtypes.contains(.photoScreenshot) == true }
    var isLoopingVideoImage: Bool { !isVideo && asset?.playbackStyle == .videoLooping }
    var isLive: Bool {
        guard !isVideo && !isLoopingVideoImage else { return false }
        return asset?.playbackStyle == .livePhoto || asset?.mediaSubtypes.contains(.photoLive) == true
    }
    var isAnimated: Bool { demoAnimated || (!isVideo && asset?.playbackStyle == .imageAnimated) }
    var isDynamic: Bool { isLive || isAnimated || isLoopingVideoImage }
    var location: CLLocation? { asset?.location ?? demoLocation }
    var durationSeconds: TimeInterval { asset?.duration ?? demoDuration }
    var pixelWidth: Int { asset?.pixelWidth ?? 0 }
    var pixelHeight: Int { asset?.pixelHeight ?? 0 }
    var pixelCount: Int { pixelWidth * pixelHeight }
    var aspectRatio: CGFloat {
        guard let asset, asset.pixelHeight > 0 else { return 3.0 / 4.0 }
        return CGFloat(asset.pixelWidth) / CGFloat(asset.pixelHeight)
    }

    /// Deterministic cross-device fallback fingerprint when PHCloudIdentifier is unavailable.
    var contentFingerprint: String {
        guard let asset else { return "demo:\(id)" }
        let ts = Int((asset.creationDate?.timeIntervalSince1970 ?? 0).rounded())
        let kind = isVideo ? "v" : "i"
        let durTenths = Int((asset.duration * 10).rounded())
        return "fp:\(ts):\(kind):\(asset.pixelWidth)x\(asset.pixelHeight):\(durTenths)"
    }

    var duration: String {
        let total = max(0, Int(durationSeconds.rounded()))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }

    var day: String { date?.formatted(.dateTime.locale(.china).year().month().day()) ?? "日期未知" }
    var time: String { date?.formatted(.dateTime.locale(.china).hour().minute()) ?? "" }
    var month: String { date?.formatted(.dateTime.locale(.china).year().month()) ?? "日期未知" }

    static func == (lhs: Media, rhs: Media) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

extension Locale {
    static let china = Locale(identifier: "zh_CN")
}

struct Snapshot {
    var items = [Media]()
    var favorites = Set<String>()

    static func samples(now: Date = .now) -> Snapshot {
        var result = Snapshot()
        let calendar = Calendar.current
        let demoPlaces: [(CLLocation?, String?)] = [
            (CLLocation(coordinate: CLLocationCoordinate2D(latitude: 30.2429, longitude: 120.1487), altitude: 18, horizontalAccuracy: 10, verticalAccuracy: 10, timestamp: now), "浙江省杭州市 · 西湖区"),
            (CLLocation(coordinate: CLLocationCoordinate2D(latitude: 31.2304, longitude: 121.4737), altitude: 12, horizontalAccuracy: 10, verticalAccuracy: 10, timestamp: now), "上海市 · 黄浦区"),
            (CLLocation(coordinate: CLLocationCoordinate2D(latitude: 39.9042, longitude: 116.4074), altitude: 44, horizontalAccuracy: 10, verticalAccuracy: 10, timestamp: now), "北京市 · 东城区"),
            (CLLocation(coordinate: CLLocationCoordinate2D(latitude: 25.5180, longitude: 119.7900), altitude: 8, horizontalAccuracy: 10, verticalAccuracy: 10, timestamp: now), "福建省福州市 · 平潭县"),
            (CLLocation(coordinate: CLLocationCoordinate2D(latitude: 40.0359, longitude: 94.8091), altitude: 1346, horizontalAccuracy: 10, verticalAccuracy: 10, timestamp: now), "甘肃省酒泉市 · 敦煌市"),
            (CLLocation(coordinate: CLLocationCoordinate2D(latitude: 22.5431, longitude: 114.0579), altitude: 15, horizontalAccuracy: 10, verticalAccuracy: 10, timestamp: now), "广东省深圳市 · 福田区"),
            (CLLocation(coordinate: CLLocationCoordinate2D(latitude: 30.5728, longitude: 104.0668), altitude: 500, horizontalAccuracy: 10, verticalAccuracy: 10, timestamp: now), "四川省成都市 · 锦江区"),
            (CLLocation(coordinate: CLLocationCoordinate2D(latitude: 26.8721, longitude: 100.2299), altitude: 2418, horizontalAccuracy: 10, verticalAccuracy: 10, timestamp: now), "云南省丽江市 · 古城区")
        ]
        // 8 sample photos (demo images sample0..sample7)
        for (i, days) in [0, 0, 12, 45, 45, 91, 170, 365].enumerated() {
            let yearAgo = calendar.date(byAdding: .year, value: -1, to: now)
            let date = i == 7 ? yearAgo : calendar.date(byAdding: .day, value: -days, to: now)
            let time = date.flatMap { calendar.date(bySettingHour: 17 - i, minute: 24, second: 0, of: $0) }
            let place = demoPlaces[i % demoPlaces.count]
            result.items.append(Media(
                id: "sample\(i)",
                date: time,
                asset: nil,
                demoVideo: false,
                demoAnimated: i == 1,
                demoSize: Int64(2_400_000 + i * 350_000),
                demoLocation: place.0,
                demoPlaceName: place.1
            ))
        }
        // 3 demo videos using sample artwork as preview backdrop in demo mode
        for (i, days) in [3, 28, 120].enumerated() {
            let date = calendar.date(byAdding: .day, value: -days, to: now)
            let time = date.flatMap { calendar.date(bySettingHour: 19 - i, minute: 10, second: 0, of: $0) }
            let place = demoPlaces[(i + 3) % demoPlaces.count]
            result.items.append(Media(
                id: "demoVideo\(i)",
                date: time,
                asset: nil,
                demoVideo: true,
                demoSize: Int64(18_500_000 + i * 9_200_000),
                demoDuration: TimeInterval(14 + i * 19),
                demoLocation: place.0,
                demoPlaceName: place.1
            ))
        }
        result.favorites = ["sample2", "sample7", "demoVideo0"]
        return result
    }
}

struct PhotoAlbumPack: Identifiable, Hashable {
    let id: UUID
    var itemIDs: [String]
    var deletedIDs: [String]
    var subtitle: String?

    init(id: UUID = UUID(), itemIDs: [String], deletedIDs: [String] = [], subtitle: String? = nil) {
        self.id = id
        self.itemIDs = itemIDs
        self.deletedIDs = deletedIDs
        self.subtitle = subtitle
    }
}

enum PhotoSortOrder: String, CaseIterable, Identifiable, Codable {
    case random = "随机抽选"
    case newestFirst = "从新到旧"
    case oldestFirst = "从旧到新"
    case randomMonth = "随机某月"
    case largestFirst = "高像素优先"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .random: "shuffle"
        case .newestFirst: "arrow.down"
        case .oldestFirst: "arrow.up"
        case .randomMonth: "calendar"
        case .largestFirst: "viewfinder"
        }
    }
}

enum VideoSortOrder: String, CaseIterable, Identifiable, Codable {
    case random = "随机刷看"
    case newestFirst = "从新到旧"
    case oldestFirst = "从旧到新"
    case longestFirst = "最长优先"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .random: "shuffle"
        case .newestFirst: "arrow.down"
        case .oldestFirst: "arrow.up"
        case .longestFirst: "timer"
        }
    }
}

enum PhotoFilter: String, CaseIterable, Identifiable, Codable {
    case all = "全部照片"
    case recent = "最近 30 天"
    case screenshots = "截屏"
    case live = "实况照片"
    case favorites = "个人收藏"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .all: "photo.on.rectangle"
        case .recent: "clock"
        case .screenshots: "iphone"
        case .live: "livephoto"
        case .favorites: "heart"
        }
    }

    static var recentStart: Date {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        return calendar.date(byAdding: .day, value: -29, to: today) ?? today
    }

    func matches(_ media: Media, favorites: Set<String>, since: Date) -> Bool {
        guard !media.isVideo else { return false }
        switch self {
        case .all: return true
        case .recent: return media.date.map { $0 >= since } ?? false
        case .screenshots: return media.isScreenshot
        case .live: return media.isLive
        case .favorites: return favorites.contains(media.id)
        }
    }
}

// MARK: - Multi-Device iCloud Sync Models (CRDT Stats + LWW Item State + Operation History)

struct DeviceStats: Codable, Equatable, Identifiable, Sendable {
    var id: String { deviceID }
    var deviceID: String
    var deviceName: String
    var platform: String
    var deletedPhotoCount: Int = 0
    var deletedVideoCount: Int = 0
    var freedBytes: Int64 = 0
    var completedGroups: Int = 0
    var lastSyncedAt: Date = .now

    var totalDeletedCount: Int { deletedPhotoCount + deletedVideoCount }

    var platformSymbol: String {
        switch platform {
        case "Mac": "laptopcomputer"
        case "iPad": "ipad"
        default: "iphone"
        }
    }
}

enum ItemSyncState: String, Codable, Equatable, Sendable {
    case kept
    case pending
    case restored
    case deleted

    var tieBreakPriority: Int {
        switch self {
        case .deleted: 4
        case .pending: 3
        case .kept: 2
        case .restored: 1
        }
    }
}

struct ItemSyncRecord: Codable, Equatable, Sendable {
    var state: ItemSyncState
    var updatedAt: TimeInterval
}

struct OperationLogEntry: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Equatable, Sendable {
        case completeGroup = "完成一组"
        case stageTrash = "移入待删"
        case commitDelete = "确认清理"
        case restore = "恢复项目"
        case favorite = "喜欢"
        case resetProgress = "重置进度"

        var symbol: String {
            switch self {
            case .completeGroup: "checkmark.circle.fill"
            case .stageTrash: "trash"
            case .commitDelete: "trash.fill"
            case .restore: "arrow.uturn.backward.circle.fill"
            case .favorite: "heart.fill"
            case .resetProgress: "arrow.counterclockwise.circle.fill"
            }
        }
    }

    var id: UUID = UUID()
    var timestamp: Date = .now
    var deviceID: String
    var deviceName: String
    var kind: Kind
    var itemCount: Int
    var freedBytes: Int64 = 0
    var detail: String = ""
}

// Persistent review progress, Done-List statistics, and conflict-free iCloud sync ledger
// (100% backward-compatible with review-v1.json).
struct Ledger: Codable, Equatable, Sendable {
    var kept: Set<String> = []
    var pending: Set<String> = []
    var deletedPhotoCount: Int = 0
    var deletedVideoCount: Int = 0
    var freedBytes: Int64 = 0
    var completedGroups: Int = 0
    var photoSort: PhotoSortOrder = .random
    var videoSort: VideoSortOrder = .random
    var batchSize: Int = 10
    var hasConfirmedDeletionOnce: Bool = false

    // v2 iCloud sync metadata & CRDT structures
    var schemaVersion: Int = 2
    var updatedAt: TimeInterval = 0
    var preferencesUpdatedAt: TimeInterval = 0
    var resetEpoch: TimeInterval = 0
    var legacyDeletedPhotoCount: Int = 0
    var legacyDeletedVideoCount: Int = 0
    var legacyFreedBytes: Int64 = 0
    var legacyCompletedGroups: Int = 0
    var deviceStats: [String: DeviceStats] = [:]
    var itemRecords: [String: ItemSyncRecord] = [:]
    var operationLogs: [OperationLogEntry] = []

    var reviewed: Set<String> { kept.union(pending) }
    var totalDeletedCount: Int { deletedPhotoCount + deletedVideoCount }

    var sortedDeviceStats: [DeviceStats] {
        deviceStats.values.sorted { lhs, rhs in
            if lhs.lastSyncedAt != rhs.lastSyncedAt {
                return lhs.lastSyncedAt > rhs.lastSyncedAt
            }
            return lhs.deviceName < rhs.deviceName
        }
    }

    struct Mark: Equatable {
        var kept: Bool
        var pending: Bool
    }

    subscript(id: String) -> Mark {
        get { Mark(kept: kept.contains(id), pending: pending.contains(id)) }
        set {
            if newValue.kept { kept.insert(id) } else { kept.remove(id) }
            if newValue.pending { pending.insert(id) } else { pending.remove(id) }
        }
    }

    mutating func forget(_ ids: Set<String>) {
        pending.subtract(ids)
        kept.subtract(ids)
    }

    func confirmed(_ selected: Set<String>, accessible: Set<String>) -> Set<String> {
        pending.intersection(selected).intersection(accessible)
    }

    mutating func recordDeviceDelta(
        deviceID: String,
        deviceName: String,
        platform: String,
        deletedPhotos: Int = 0,
        deletedVideos: Int = 0,
        freedBytes deltaBytes: Int64 = 0,
        completedGroups deltaGroups: Int = 0,
        at now: Date = .now
    ) {
        var stats = deviceStats[deviceID] ?? DeviceStats(
            deviceID: deviceID,
            deviceName: deviceName,
            platform: platform,
            lastSyncedAt: now
        )
        stats.deviceName = deviceName
        stats.platform = platform
        stats.deletedPhotoCount += max(0, deletedPhotos)
        stats.deletedVideoCount += max(0, deletedVideos)
        stats.freedBytes += max(0, deltaBytes)
        stats.completedGroups += max(0, deltaGroups)
        stats.lastSyncedAt = max(stats.lastSyncedAt, now)
        deviceStats[deviceID] = stats
        updatedAt = max(updatedAt, now.timeIntervalSince1970)
        recalculateAggregates()
    }

    mutating func touchDevice(deviceID: String, deviceName: String, platform: String, at now: Date = .now) {
        var stats = deviceStats[deviceID] ?? DeviceStats(
            deviceID: deviceID,
            deviceName: deviceName,
            platform: platform,
            lastSyncedAt: now
        )
        stats.deviceName = deviceName
        stats.platform = platform
        stats.lastSyncedAt = max(stats.lastSyncedAt, now)
        deviceStats[deviceID] = stats
    }

    mutating func recordItemState(_ syncKey: String, state: ItemSyncState, at timestamp: TimeInterval = Date.now.timeIntervalSince1970) {
        guard !syncKey.isEmpty else { return }
        if let existing = itemRecords[syncKey], existing.updatedAt > timestamp {
            return
        }
        itemRecords[syncKey] = ItemSyncRecord(state: state, updatedAt: timestamp)
        updatedAt = max(updatedAt, timestamp)
        pruneItemRecordsIfNeeded()
    }

    mutating func appendLog(_ entry: OperationLogEntry, limit: Int = 120) {
        operationLogs.removeAll { $0.id == entry.id }
        operationLogs.insert(entry, at: 0)
        operationLogs.sort { $0.timestamp > $1.timestamp }
        if operationLogs.count > limit {
            operationLogs = Array(operationLogs.prefix(limit))
        }
        updatedAt = max(updatedAt, entry.timestamp.timeIntervalSince1970)
    }

    mutating func recalculateAggregates() {
        let sumPhotos = deviceStats.values.reduce(0) { $0 + $1.deletedPhotoCount }
        let sumVideos = deviceStats.values.reduce(0) { $0 + $1.deletedVideoCount }
        let sumBytes = deviceStats.values.reduce(Int64(0)) { $0 + $1.freedBytes }
        let sumGroups = deviceStats.values.reduce(0) { $0 + $1.completedGroups }

        deletedPhotoCount = max(legacyDeletedPhotoCount + sumPhotos, deletedPhotoCount)
        deletedVideoCount = max(legacyDeletedVideoCount + sumVideos, deletedVideoCount)
        freedBytes = max(legacyFreedBytes + sumBytes, freedBytes)
        completedGroups = max(legacyCompletedGroups + sumGroups, completedGroups)
    }

    private mutating func pruneItemRecordsIfNeeded(maxCount: Int = 30_000) {
        guard itemRecords.count > maxCount else { return }
        let ordered = itemRecords.sorted { $0.value.updatedAt > $1.value.updatedAt }
        itemRecords = Dictionary(uniqueKeysWithValues: ordered.prefix(maxCount).map { ($0.key, $0.value) })
    }

    /// Commutative, associative, idempotent CRDT merge between local and remote ledgers.
    func merged(with remote: Ledger) -> Ledger {
        var result = self
        result.schemaVersion = max(schemaVersion, remote.schemaVersion)
        result.updatedAt = max(updatedAt, remote.updatedAt)
        result.resetEpoch = max(resetEpoch, remote.resetEpoch)
        result.hasConfirmedDeletionOnce = hasConfirmedDeletionOnce || remote.hasConfirmedDeletionOnce

        // Preferences: latest timestamp wins
        if remote.preferencesUpdatedAt > preferencesUpdatedAt {
            result.photoSort = remote.photoSort
            result.videoSort = remote.videoSort
            result.batchSize = max(1, min(100, remote.batchSize))
            result.preferencesUpdatedAt = remote.preferencesUpdatedAt
        }

        // Legacy baseline counters: take monotonic max
        result.legacyDeletedPhotoCount = max(legacyDeletedPhotoCount, remote.legacyDeletedPhotoCount)
        result.legacyDeletedVideoCount = max(legacyDeletedVideoCount, remote.legacyDeletedVideoCount)
        result.legacyFreedBytes = max(legacyFreedBytes, remote.legacyFreedBytes)
        result.legacyCompletedGroups = max(legacyCompletedGroups, remote.legacyCompletedGroups)

        // Per-device G-Counter CRDT merge (never loses or double-counts offline multi-device work)
        var mergedDevices = deviceStats
        for (devID, remoteStats) in remote.deviceStats {
            if let localStats = mergedDevices[devID] {
                let newerMeta = remoteStats.lastSyncedAt >= localStats.lastSyncedAt ? remoteStats : localStats
                mergedDevices[devID] = DeviceStats(
                    deviceID: devID,
                    deviceName: newerMeta.deviceName,
                    platform: newerMeta.platform,
                    deletedPhotoCount: max(localStats.deletedPhotoCount, remoteStats.deletedPhotoCount),
                    deletedVideoCount: max(localStats.deletedVideoCount, remoteStats.deletedVideoCount),
                    freedBytes: max(localStats.freedBytes, remoteStats.freedBytes),
                    completedGroups: max(localStats.completedGroups, remoteStats.completedGroups),
                    lastSyncedAt: max(localStats.lastSyncedAt, remoteStats.lastSyncedAt)
                )
            } else {
                mergedDevices[devID] = remoteStats
            }
        }
        result.deviceStats = mergedDevices

        // Recompute global aggregates monotonically
        let sumPhotos = mergedDevices.values.reduce(0) { $0 + $1.deletedPhotoCount }
        let sumVideos = mergedDevices.values.reduce(0) { $0 + $1.deletedVideoCount }
        let sumBytes = mergedDevices.values.reduce(Int64(0)) { $0 + $1.freedBytes }
        let sumGroups = mergedDevices.values.reduce(0) { $0 + $1.completedGroups }

        result.deletedPhotoCount = max(result.legacyDeletedPhotoCount + sumPhotos, max(deletedPhotoCount, remote.deletedPhotoCount))
        result.deletedVideoCount = max(result.legacyDeletedVideoCount + sumVideos, max(deletedVideoCount, remote.deletedVideoCount))
        result.freedBytes = max(result.legacyFreedBytes + sumBytes, max(freedBytes, remote.freedBytes))
        result.completedGroups = max(result.legacyCompletedGroups + sumGroups, max(completedGroups, remote.completedGroups))

        // Per-item LWW state merge keyed by cross-device sync keys
        var mergedItems = itemRecords
        for (key, remoteRec) in remote.itemRecords {
            if let localRec = mergedItems[key] {
                if remoteRec.updatedAt > localRec.updatedAt {
                    mergedItems[key] = remoteRec
                } else if remoteRec.updatedAt == localRec.updatedAt,
                          remoteRec.state.tieBreakPriority > localRec.state.tieBreakPriority {
                    mergedItems[key] = remoteRec
                }
            } else {
                mergedItems[key] = remoteRec
            }
        }
        // Honor global resetProgress epoch: any .kept record older than resetEpoch becomes cleared
        if result.resetEpoch > 0 {
            for (key, rec) in mergedItems where rec.state == .kept && rec.updatedAt < result.resetEpoch {
                mergedItems.removeValue(forKey: key)
            }
        }
        result.itemRecords = mergedItems
        result.pruneItemRecordsIfNeeded()

        // Deduplicated, newest-first operation history
        var seenLogs: [UUID: OperationLogEntry] = [:]
        for entry in operationLogs { seenLogs[entry.id] = entry }
        for entry in remote.operationLogs { seenLogs[entry.id] = entry }
        result.operationLogs = seenLogs.values.sorted { $0.timestamp > $1.timestamp }
        if result.operationLogs.count > 120 {
            result.operationLogs = Array(result.operationLogs.prefix(120))
        }

        // Preserve local kept/pending (caller materializes itemRecords onto current device local IDs)
        if remote.resetEpoch > resetEpoch {
            result.kept.removeAll()
        }
        return result
    }

    /// Lightweight representation for NSUbiquitousKeyValueStore (keeps payload safely under 64 KB).
    func compactForKeyValueStore(maxItemRecords: Int = 280, maxLogs: Int = 40) -> Ledger {
        var copy = self
        copy.kept = []
        copy.pending = []
        if copy.itemRecords.count > maxItemRecords {
            let newest = copy.itemRecords.sorted { $0.value.updatedAt > $1.value.updatedAt }.prefix(maxItemRecords)
            copy.itemRecords = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
        }
        if copy.operationLogs.count > maxLogs {
            copy.operationLogs = Array(copy.operationLogs.prefix(maxLogs))
        }
        return copy
    }

    init(
        kept: Set<String> = [],
        pending: Set<String> = [],
        deletedPhotoCount: Int = 0,
        deletedVideoCount: Int = 0,
        freedBytes: Int64 = 0,
        completedGroups: Int = 0,
        photoSort: PhotoSortOrder = .random,
        videoSort: VideoSortOrder = .random,
        batchSize: Int = 10,
        hasConfirmedDeletionOnce: Bool = false,
        schemaVersion: Int = 2,
        updatedAt: TimeInterval = 0,
        preferencesUpdatedAt: TimeInterval = 0,
        resetEpoch: TimeInterval = 0,
        legacyDeletedPhotoCount: Int? = nil,
        legacyDeletedVideoCount: Int? = nil,
        legacyFreedBytes: Int64? = nil,
        legacyCompletedGroups: Int? = nil,
        deviceStats: [String: DeviceStats] = [:],
        itemRecords: [String: ItemSyncRecord] = [:],
        operationLogs: [OperationLogEntry] = []
    ) {
        self.kept = kept
        self.pending = pending
        self.deletedPhotoCount = deletedPhotoCount
        self.deletedVideoCount = deletedVideoCount
        self.freedBytes = freedBytes
        self.completedGroups = completedGroups
        self.photoSort = photoSort
        self.videoSort = videoSort
        self.batchSize = max(1, min(100, batchSize))
        self.hasConfirmedDeletionOnce = hasConfirmedDeletionOnce
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.preferencesUpdatedAt = preferencesUpdatedAt
        self.resetEpoch = resetEpoch
        self.legacyDeletedPhotoCount = legacyDeletedPhotoCount ?? (deviceStats.isEmpty ? deletedPhotoCount : 0)
        self.legacyDeletedVideoCount = legacyDeletedVideoCount ?? (deviceStats.isEmpty ? deletedVideoCount : 0)
        self.legacyFreedBytes = legacyFreedBytes ?? (deviceStats.isEmpty ? freedBytes : 0)
        self.legacyCompletedGroups = legacyCompletedGroups ?? (deviceStats.isEmpty ? completedGroups : 0)
        self.deviceStats = deviceStats
        self.itemRecords = itemRecords
        self.operationLogs = operationLogs
    }

    enum CodingKeys: String, CodingKey {
        case kept, pending, deletedPhotoCount, deletedVideoCount, freedBytes, completedGroups
        case photoSort, videoSort, batchSize, hasConfirmedDeletionOnce
        case schemaVersion, updatedAt, preferencesUpdatedAt, resetEpoch
        case legacyDeletedPhotoCount, legacyDeletedVideoCount, legacyFreedBytes, legacyCompletedGroups
        case deviceStats, itemRecords, operationLogs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kept = try c.decodeIfPresent(Set<String>.self, forKey: .kept) ?? []
        pending = try c.decodeIfPresent(Set<String>.self, forKey: .pending) ?? []
        deletedPhotoCount = try c.decodeIfPresent(Int.self, forKey: .deletedPhotoCount) ?? 0
        deletedVideoCount = try c.decodeIfPresent(Int.self, forKey: .deletedVideoCount) ?? 0
        freedBytes = try c.decodeIfPresent(Int64.self, forKey: .freedBytes) ?? 0
        completedGroups = try c.decodeIfPresent(Int.self, forKey: .completedGroups) ?? 0
        photoSort = try c.decodeIfPresent(PhotoSortOrder.self, forKey: .photoSort) ?? .random
        videoSort = try c.decodeIfPresent(VideoSortOrder.self, forKey: .videoSort) ?? .random
        let rawBatch = try c.decodeIfPresent(Int.self, forKey: .batchSize) ?? 10
        batchSize = max(1, min(100, rawBatch))
        hasConfirmedDeletionOnce = try c.decodeIfPresent(Bool.self, forKey: .hasConfirmedDeletionOnce) ?? false

        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        updatedAt = try c.decodeIfPresent(TimeInterval.self, forKey: .updatedAt) ?? 0
        preferencesUpdatedAt = try c.decodeIfPresent(TimeInterval.self, forKey: .preferencesUpdatedAt) ?? 0
        resetEpoch = try c.decodeIfPresent(TimeInterval.self, forKey: .resetEpoch) ?? 0
        deviceStats = try c.decodeIfPresent([String: DeviceStats].self, forKey: .deviceStats) ?? [:]
        legacyDeletedPhotoCount = try c.decodeIfPresent(Int.self, forKey: .legacyDeletedPhotoCount) ?? (deviceStats.isEmpty ? deletedPhotoCount : 0)
        legacyDeletedVideoCount = try c.decodeIfPresent(Int.self, forKey: .legacyDeletedVideoCount) ?? (deviceStats.isEmpty ? deletedVideoCount : 0)
        legacyFreedBytes = try c.decodeIfPresent(Int64.self, forKey: .legacyFreedBytes) ?? (deviceStats.isEmpty ? freedBytes : 0)
        legacyCompletedGroups = try c.decodeIfPresent(Int.self, forKey: .legacyCompletedGroups) ?? (deviceStats.isEmpty ? completedGroups : 0)
        itemRecords = try c.decodeIfPresent([String: ItemSyncRecord].self, forKey: .itemRecords) ?? [:]
        operationLogs = try c.decodeIfPresent([OperationLogEntry].self, forKey: .operationLogs) ?? []
    }
}

enum PhotoGesture: Equatable {
    case previous, next, delete

    static func resolve(x: CGFloat, y: CGFloat, horizontalThreshold: CGFloat = 55, deleteThreshold: CGFloat = 95) -> PhotoGesture? {
        if y <= -deleteThreshold && abs(y) > abs(x) * 1.15 {
            return .delete
        }
        if abs(x) >= horizontalThreshold && abs(x) > abs(y) * 1.15 {
            return x < 0 ? .next : .previous
        }
        return nil
    }
}

enum Formatters {
    static func byteString(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 MB" }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB, .useKB]
        formatter.countStyle = .file
        formatter.includesUnit = true
        return formatter.string(fromByteCount: bytes)
    }
}
