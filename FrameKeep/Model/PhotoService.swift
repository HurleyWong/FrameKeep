import Photos
import Foundation
import AVFoundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

final class PhotoObserver: NSObject, PHPhotoLibraryChangeObserver {
    let update: @Sendable () -> Void
    init(update: @escaping @Sendable () -> Void) { self.update = update }
    func photoLibraryDidChange(_ changeInstance: PHChange) { update() }
    deinit { PHPhotoLibrary.shared().unregisterChangeObserver(self) }
}

enum LibraryIssue: LocalizedError {
    case changed, locked
    var errorDescription: String? {
        switch self {
        case .changed: "照片或视频已发生变化，请刷新后重试。"
        case .locked: "系统不允许修改此项目，请检查照片权限。"
        }
    }
}

enum PhotoService {
    static func read() -> Snapshot {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = NSPredicate(
            format: "mediaType == %d OR mediaType == %d",
            PHAssetMediaType.image.rawValue,
            PHAssetMediaType.video.rawValue
        )
        var data = Snapshot()
        PHAsset.fetchAssets(with: options).enumerateObjects { asset, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            data.items.append(Media(id: asset.localIdentifier, date: asset.creationDate, asset: asset))
            if asset.isFavorite { data.favorites.insert(asset.localIdentifier) }
        }
        return data
    }

    /// Maps device-local PHAsset identifiers to globally stable iCloud Photos identifiers (`PHCloudIdentifier`)
    /// so reviewed/pending state matches accurately across iPhone, iPad, and Mac.
    nonisolated static func resolveCloudKeys(for items: [Media]) -> [String: String] {
        let localItems = items.filter { $0.asset != nil }
        guard !localItems.isEmpty else { return [:] }

        var result: [String: String] = [:]
        result.reserveCapacity(localItems.count)
        let library = PHPhotoLibrary.shared()
        let chunkSize = 500
        var offset = 0

        while offset < localItems.count {
            if Task.isCancelled { break }
            let end = min(offset + chunkSize, localItems.count)
            let chunk = localItems[offset..<end]
            let ids = chunk.map(\.id)
            let mappings = library.cloudIdentifierMappings(forLocalIdentifiers: ids)

            for item in chunk {
                if let mapping = mappings[item.id], case .success(let cloudID) = mapping {
                    result[item.id] = "cloud:\(cloudID.stringValue)"
                } else {
                    result[item.id] = item.contentFingerprint
                }
            }
            offset = end
        }
        return result
    }

    static func changeFavorite(_ id: String, to favorite: Bool) async throws {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject,
              asset.canPerform(.properties) else { throw LibraryIssue.locked }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest(for: asset).isFavorite = favorite
        }
    }

    static func delete(_ ids: Set<String>) async throws {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: Array(ids), options: nil)
        guard assets.count == ids.count, assets.count > 0 else { throw LibraryIssue.changed }
        for i in 0..<assets.count where !assets.object(at: i).canPerform(.delete) {
            throw LibraryIssue.locked
        }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(assets)
        }
    }

    nonisolated static func fileSize(for asset: PHAsset) -> Int64 {
        let resources = PHAssetResource.assetResources(for: asset)
        let preferred: PHAssetResource? = resources.first(where: {
            $0.type == .fullSizePhoto || $0.type == .fullSizeVideo
        }) ?? resources.first(where: {
            $0.type == .photo || $0.type == .video
        }) ?? resources.first
        guard let resource = preferred else { return 0 }
        if let number = resource.value(forKey: "fileSize") as? NSNumber {
            return number.int64Value
        }
        return 0
    }

    static func loadShareItems(for item: Media) async -> [Any] {
        guard let asset = item.asset else {
            let imageName = item.demoVideo ? "sample\(abs(item.id.hashValue) % 8).jpg" : "\(item.id).jpg"
            if let image = PlatformImage.bundledSample(named: imageName) {
                return [image]
            }
            return []
        }

        if item.isVideo {
            if let url = await exportVideoURL(for: asset) {
                return [url]
            }
            return []
        } else {
            if let image = await loadFullImage(for: asset) {
                return [image]
            }
            return []
        }
    }

    private static func loadFullImage(for asset: PHAsset) async -> PlatformImage? {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            options.isSynchronous = false
            var resumed = false
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
                guard !resumed else { return }
                resumed = true
                if let data, let image = PlatformImage.fromData(data) {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func exportVideoURL(for asset: PHAsset) async -> URL? {
        let avAsset: AVAsset? = await withCheckedContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            var resumed = false
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { result, _, _ in
                guard !resumed else { return }
                resumed = true
                continuation.resume(returning: result)
            }
        }

        if let urlAsset = avAsset as? AVURLAsset {
            let ext = urlAsset.url.pathExtension.isEmpty ? "mov" : urlAsset.url.pathExtension
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("FrameKeep-share-\(UUID().uuidString).\(ext)")
            do {
                try FileManager.default.copyItem(at: urlAsset.url, to: dest)
                return dest
            } catch {
                return urlAsset.url
            }
        }

        // Fallback via PHAssetResourceManager (e.g. slow-mo / composition)
        let resources = PHAssetResource.assetResources(for: asset)
        guard let resource = resources.first(where: { $0.type == .fullSizeVideo || $0.type == .video }) ?? resources.first else {
            return nil
        }
        let ext = (resource.originalFilename as NSString).pathExtension
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("FrameKeep-share-\(UUID().uuidString).\(ext.isEmpty ? "mov" : ext)")
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        return await withCheckedContinuation { continuation in
            PHAssetResourceManager.default().writeData(for: resource, toFile: dest, options: options) { error in
                continuation.resume(returning: error == nil ? dest : nil)
            }
        }
    }
}
