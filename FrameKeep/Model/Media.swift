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

// Persistent review progress and Done-List statistics (backward-compatible with review-v1.json).
struct Ledger: Codable, Equatable {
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

    var reviewed: Set<String> { kept.union(pending) }
    var totalDeletedCount: Int { deletedPhotoCount + deletedVideoCount }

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
        hasConfirmedDeletionOnce: Bool = false
    ) {
        self.kept = kept
        self.pending = pending
        self.deletedPhotoCount = deletedPhotoCount
        self.deletedVideoCount = deletedVideoCount
        self.freedBytes = freedBytes
        self.completedGroups = completedGroups
        self.photoSort = photoSort
        self.videoSort = videoSort
        self.batchSize = batchSize
        self.hasConfirmedDeletionOnce = hasConfirmedDeletionOnce
    }

    enum CodingKeys: String, CodingKey {
        case kept, pending, deletedPhotoCount, deletedVideoCount, freedBytes, completedGroups, photoSort, videoSort, batchSize, hasConfirmedDeletionOnce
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
