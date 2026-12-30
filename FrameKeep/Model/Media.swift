import Foundation
import Photos

struct Media: Identifiable {
    let id: String
    let date: Date?
    let asset: PHAsset?
    var isVideo: Bool { asset?.mediaType == .video }
    var isScreenshot: Bool { asset?.mediaSubtypes.contains(.photoScreenshot) == true }
    var isLive: Bool { asset?.mediaSubtypes.contains(.photoLive) == true }
    var isAnimated: Bool { asset?.playbackStyle == .imageAnimated }
    var duration: String {
        let seconds = Int(asset?.duration ?? 0)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
    var day: String { date?.formatted(.dateTime.locale(.china).year().month().day()) ?? "日期未知" }
    var time: String { date?.formatted(.dateTime.locale(.china).hour().minute()) ?? "" }
    var month: String { date?.formatted(.dateTime.locale(.china).year().month()) ?? "日期未知" }
}

extension Locale {
    static let china = Locale(identifier: "zh_CN")
}

struct Album: Identifiable {
    let id: String
    let name: String
    var members: Set<String>
    var cover: String?
    var collection: PHAssetCollection?
}

struct Snapshot {
    var items = [Media]()
    var albums = [Album]()
    var favorites = Set<String>()

    static func samples(now: Date = .now) -> Snapshot {
        var result = Snapshot()
        let calendar = Calendar.current
        for (i, days) in [0, 0, 12, 45, 45, 91, 170, 365].enumerated() {
            let yearAgo = calendar.date(byAdding: .year, value: -1, to: now)
            let date = i == 7 ? yearAgo : calendar.date(byAdding: .day, value: -days, to: now)
            let time = date.flatMap { calendar.date(bySettingHour: 17 - i, minute: 24, second: 0, of: $0) }
            result.items.append(Media(id: "sample\(i)", date: time, asset: nil))
        }
        result.favorites = ["sample2", "sample7"]
        for (title, i) in [("旅行", 3), ("日常", 5), ("小猫", 2), ("风景", 6)] {
            result.albums.append(Album(id: title, name: title, members: ["sample\(i)"], cover: "sample\(i)"))
        }
        return result
    }
}

enum Scope: String, CaseIterable, Identifiable {
    case all = "全部项目", recent = "最近 30 天", photos = "照片", videos = "视频", screenshots = "截屏", live = "实况照片"
    case favorites = "个人收藏", unfiled = "未归入相簿"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .all: "photo.stack"
        case .recent: "clock"
        case .videos: "video"
        case .photos: "photo"
        case .screenshots: "iphone"
        case .live: "livephoto"
        case .favorites: "heart"
        case .unfiled: "tray"
        }
    }

    static var recentStart: Date {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        return calendar.date(byAdding: .day, value: -29, to: today) ?? today
    }

    func matches(_ media: Media, favorites: Set<String>, filed: Set<String>, since: Date) -> Bool {
        switch self {
        case .all: true
        case .recent: media.date.map { $0 >= since } ?? false
        case .photos: !media.isVideo
        case .videos: media.isVideo
        case .screenshots: media.isScreenshot
        case .live: media.isLive
        case .favorites: favorites.contains(media.id)
        case .unfiled: !filed.contains(media.id)
        }
    }
}

// A staged deletion remembers whether the photo was previously reviewed.
struct Ledger: Codable, Equatable {
    var kept: Set<String> = []
    var pending: Set<String> = []
    var reviewed: Set<String> { kept.union(pending) }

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
}

enum Swipe: Equatable {
    case keep, trash, skip
    static func resolve(x: CGFloat, y: CGFloat, threshold: CGFloat) -> Swipe? {
        if abs(x) >= threshold && abs(x) > abs(y) { return x > 0 ? .keep : .trash }
        if y <= -threshold && abs(y) > abs(x) { return .skip }
        return nil
    }
}
