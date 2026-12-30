import Photos
import Foundation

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
        case .changed: "照片或相簿已发生变化，请刷新后重试。"
        case .locked: "系统不允许修改此项目，请检查照片权限或相簿来源。"
        }
    }
}

enum PhotoService {
    static func read() -> Snapshot {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d",
                                        PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        var data = Snapshot()
        PHAsset.fetchAssets(with: options).enumerateObjects { asset, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            data.items.append(Media(id: asset.localIdentifier, date: asset.creationDate, asset: asset))
            if asset.isFavorite { data.favorites.insert(asset.localIdentifier) }
        }
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
            .enumerateObjects { collection, _, stop in
                if Task.isCancelled { stop.pointee = true; return }
                guard collection.canPerform(.addContent) else { return }
                let results = PHAsset.fetchAssets(in: collection, options: options)
                var members = Set<String>()
                results.enumerateObjects { asset, _, _ in members.insert(asset.localIdentifier) }
                data.albums.append(Album(id: collection.localIdentifier, name: collection.localizedTitle ?? "未命名",
                                         members: members, cover: results.firstObject?.localIdentifier,
                                         collection: collection))
            }
        return data
    }

    static func changeFavorite(_ id: String, to favorite: Bool) async throws {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject,
              asset.canPerform(.properties) else { throw LibraryIssue.locked }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest(for: asset).isFavorite = favorite
        }
    }

    static func membership(_ id: String, in album: Album, add: Bool) async throws {
        guard let collection = album.collection, collection.canPerform(add ? .addContent : .removeContent),
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
        else { throw LibraryIssue.locked }
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "localIdentifier == %@", id)
        guard (PHAsset.fetchAssets(in: collection, options: options).count > 0) != add else {
            throw LibraryIssue.changed
        }
        try await PHPhotoLibrary.shared().performChanges {
            guard let request = PHAssetCollectionChangeRequest(for: collection) else { return }
            if add { request.addAssets([asset] as NSArray) }
            else { request.removeAssets([asset] as NSArray) }
        }
    }

    static func create(_ name: String) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: name)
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
}
