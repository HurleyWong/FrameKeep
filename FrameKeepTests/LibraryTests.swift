import XCTest
import CoreLocation
import ImageIO
import UniformTypeIdentifiers
@testable import FrameKeep

final class LibraryTests: XCTestCase {
    func testPhotoGestureResolvesHorizontalBrowseAndUpDelete() {
        XCTAssertEqual(PhotoGesture.resolve(x: -110, y: 4), .next)
        XCTAssertEqual(PhotoGesture.resolve(x: 110, y: 4), .previous)
        XCTAssertEqual(PhotoGesture.resolve(x: 5, y: -110), .delete)
        XCTAssertNil(PhotoGesture.resolve(x: 5, y: 120))
        XCTAssertNil(PhotoGesture.resolve(x: -40, y: -40))
        XCTAssertNil(PhotoGesture.resolve(x: -90, y: -90))
    }

    func testLedgerBackwardCompatibilityAndStatsRoundTrip() throws {
        let legacyJSON = Data(#"{"kept":["A","B"],"pending":["B","C"]}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(Ledger.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.kept, ["A", "B"])
        XCTAssertEqual(decodedLegacy.pending, ["B", "C"])
        XCTAssertEqual(decodedLegacy.photoSort, .random)
        XCTAssertEqual(decodedLegacy.videoSort, .random)
        XCTAssertEqual(decodedLegacy.batchSize, 10)
        XCTAssertEqual(decodedLegacy.deletedPhotoCount, 0)
        XCTAssertEqual(decodedLegacy.freedBytes, 0)
        XCTAssertFalse(decodedLegacy.hasConfirmedDeletionOnce)

        let full = Ledger(
            kept: ["A", "B"],
            pending: ["B", "C"],
            deletedPhotoCount: 12,
            deletedVideoCount: 3,
            freedBytes: 42_000_000,
            completedGroups: 5,
            photoSort: .oldestFirst,
            videoSort: .longestFirst,
            batchSize: 15,
            hasConfirmedDeletionOnce: true
        )
        let roundTripped = try JSONDecoder().decode(Ledger.self, from: JSONEncoder().encode(full))
        XCTAssertEqual(roundTripped, full)
        XCTAssertEqual(roundTripped.reviewed.count, 3)
        XCTAssertEqual(roundTripped.totalDeletedCount, 15)
        XCTAssertEqual(roundTripped.confirmed(["A", "B", "C", "D"], accessible: ["A", "B"]), ["B"])
    }

    @MainActor func testDefaultSortIsRandomWithThreeDistinctCoverAlbums() {
        let store = Library()
        store.showDemo()
        XCTAssertEqual(store.photoSort, .random)
        XCTAssertEqual(store.videoSort, .random)
        XCTAssertEqual(store.batchSize, 10)
        XCTAssertEqual(store.allPhotos.count, 8)
        XCTAssertEqual(store.allVideos.count, 3)

        // Photo home shows 3 random albums, each with distinct first-photo covers
        XCTAssertEqual(store.photoPacks.count, 3)
        let covers = store.photoPacks.compactMap { $0.itemIDs.first }
        XCTAssertEqual(Set(covers).count, 3)
        for pack in store.photoPacks {
            XCTAssertEqual(pack.itemIDs.count, 8)
        }
    }

    @MainActor func testPhotoSortModesAndPackCompletion() throws {
        let store = Library()
        store.showDemo()
        XCTAssertEqual(store.batchSize, 10)
        store.batchSize = 15
        XCTAssertEqual(store.batchSize, 15)
        store.batchSize = 42
        XCTAssertEqual(store.batchSize, 42)
        store.batchSize = 0
        XCTAssertEqual(store.batchSize, 1)
        store.batchSize = 250
        XCTAssertEqual(store.batchSize, 100)
        store.batchSize = 5

        store.photoSort = .newestFirst
        let firstPack = try XCTUnwrap(store.photoPacks.first)
        XCTAssertEqual(firstPack.itemIDs.first, "sample0")
        XCTAssertEqual(firstPack.itemIDs.count, 5)

        store.photoSort = .oldestFirst
        let oldestFirstPack = try XCTUnwrap(store.photoPacks.first)
        XCTAssertEqual(oldestFirstPack.itemIDs.first, "sample7")

        store.completePack(oldestFirstPack.id)
        XCTAssertEqual(store.ledger.completedGroups, 1)
        XCTAssertEqual(store.ledger.kept.count, 5)
        XCTAssertEqual(store.unreviewedPhotoCount, 3)
    }

    @MainActor func testStagingUndoAndCommitDeletionInsidePack() async throws {
        let store = Library()
        store.showDemo()
        store.photoSort = .newestFirst
        let pack = try XCTUnwrap(store.photoPacks.first)
        let target = try XCTUnwrap(store.items(in: pack.id).first)

        await store.perform(.trash, on: target.id, inPack: pack.id)
        XCTAssertEqual(store.bin.count, 1)
        XCTAssertEqual(store.items(in: pack.id).count, 7)
        XCTAssertEqual(store.deletedItems(in: pack.id).map(\.id), [target.id])

        // Undo puts it right back into the active pack at index 0
        let restoredID = await store.undo()
        XCTAssertEqual(restoredID, target.id)
        XCTAssertTrue(store.bin.isEmpty)
        XCTAssertEqual(store.items(in: pack.id).first?.id, target.id)
        XCTAssertTrue(store.deletedItems(in: pack.id).isEmpty)

        // Stage again and confirm delete
        await store.perform(.trash, on: target.id, inPack: pack.id)
        await store.commitDeletion([target.id])
        XCTAssertEqual(store.allPhotos.count, 7)
        XCTAssertTrue(store.bin.isEmpty)
        XCTAssertEqual(store.ledger.deletedPhotoCount, 1)
        XCTAssertGreaterThan(store.ledger.freedBytes, 0)
    }

    @MainActor func testVideoSortFavoriteAndDeletion() async throws {
        let store = Library()
        store.showDemo()
        store.videoSort = .longestFirst
        XCTAssertEqual(store.videoFeed.map(\.id), ["demoVideo2", "demoVideo1", "demoVideo0"])

        let firstVideo = try XCTUnwrap(store.videoFeed.first)
        store.markVideoViewed(firstVideo.id)
        XCTAssertEqual(store.reviewedVideoCount, 1)

        await store.perform(.favorite(true), on: firstVideo.id)
        XCTAssertTrue(store.favorites.contains(firstVideo.id))

        await store.perform(.trash, on: firstVideo.id)
        XCTAssertEqual(store.videoFeed.count, 2)
        await store.commitDeletion([firstVideo.id])
        XCTAssertEqual(store.ledger.deletedVideoCount, 1)
        XCTAssertEqual(store.allVideos.count, 2)
    }

    @MainActor func testDayLookupAndResetProgress() async throws {
        let store = Library()
        store.showDemo()
        let first = try XCTUnwrap(store.index["sample0"])
        XCTAssertEqual(store.day(of: first).count, 2)

        await store.perform(.trash, on: "sample1")
        XCTAssertEqual(store.day(of: first).count, 1)

        let pack = try XCTUnwrap(store.photoPacks.first)
        store.completePack(pack.id)
        XCTAssertFalse(store.ledger.kept.isEmpty)
        store.resetProgress()
        XCTAssertTrue(store.ledger.kept.isEmpty)
        XCTAssertEqual(store.bin.count, 1)
    }

    @MainActor func testOneTimeDeletionPromptFlag() async throws {
        let store = Library()
        store.showDemo()
        XCTAssertTrue(store.needsFirstDeletionPrompt)

        store.markFirstDeletionConfirmed()
        XCTAssertFalse(store.needsFirstDeletionPrompt)
        XCTAssertTrue(store.ledger.hasConfirmedDeletionOnce)

        // Fresh store also flips flag on direct commitDeletion
        let store2 = Library()
        store2.showDemo()
        XCTAssertTrue(store2.needsFirstDeletionPrompt)
        await store2.perform(.trash, on: "sample0")
        await store2.commitDeletion(["sample0"])
        XCTAssertFalse(store2.needsFirstDeletionPrompt)
    }

    @MainActor func testDynamicMediaLocationAndGifSequenceDecoding() throws {
        let store = Library()
        store.showDemo()

        let staticPhoto = try XCTUnwrap(store.index["sample0"])
        XCTAssertFalse(staticPhoto.isDynamic)
        XCTAssertNotNil(staticPhoto.location)
        XCTAssertEqual(LocationResolver.shared.cachedShortName(for: staticPhoto), "浙江省杭州市 · 西湖区")

        let gifPhoto = try XCTUnwrap(store.index["sample1"])
        XCTAssertTrue(gifPhoto.isAnimated)
        XCTAssertTrue(gifPhoto.isDynamic)
        XCTAssertFalse(gifPhoto.isLive)

        let coordText = LocationResolver.coordinateString(CLLocationCoordinate2D(latitude: 30.2429, longitude: 120.1487))
        XCTAssertEqual(coordText, "30.2429° N, 120.1487° E")

        // Synthesize a 5-frame real GIF in memory and verify full + subsampled decoding
        let gifData = try makeSyntheticGIF(frameCount: 5, delayPerFrame: 0.12)
        let sequence = try XCTUnwrap(AnimatedSequence.decode(from: gifData))
        XCTAssertEqual(sequence.frames.count, 5)
        XCTAssertEqual(sequence.keyTimes.count, 5)
        XCTAssertEqual(sequence.duration, 0.60, accuracy: 0.05)

        let subsampled = try XCTUnwrap(AnimatedSequence.decode(from: gifData, maxFrames: 2))
        XCTAssertLessThanOrEqual(subsampled.frames.count, 3)
        XCTAssertGreaterThanOrEqual(subsampled.frames.count, 2)
        XCTAssertEqual(subsampled.duration, 0.60, accuracy: 0.05)
    }

    private func makeSyntheticGIF(frameCount: Int, delayPerFrame: Double) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.gif.identifier as CFString, frameCount, nil) else {
            throw XCTSkip("Could not create GIF destination")
        }
        let gifProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary
        CGImageDestinationSetProperties(dest, gifProps)

        let frameProps = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFUnclampedDelayTime: delayPerFrame,
                kCGImagePropertyGIFDelayTime: delayPerFrame
            ]
        ] as CFDictionary

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        for i in 0..<frameCount {
            guard let ctx = CGContext(
                data: nil,
                width: 16,
                height: 16,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { continue }
            ctx.setFillColor(red: CGFloat(i) / CGFloat(max(1, frameCount)), green: 0.4, blue: 0.8, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
            if let img = ctx.makeImage() {
                CGImageDestinationAddImage(dest, img, frameProps)
            }
        }
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return data as Data
    }

    func testCRDTMultiDeviceMergePreservesStatsLogsAndPreferences() throws {
        let log1 = OperationLogEntry(
            timestamp: Date(timeIntervalSince1970: 100),
            deviceID: "dev-iphone",
            deviceName: "Hurley 的 iPhone",
            kind: .commitDelete,
            itemCount: 10,
            freedBytes: 45_000_000,
            detail: "清理 10 张照片"
        )
        let log2 = OperationLogEntry(
            timestamp: Date(timeIntervalSince1970: 200),
            deviceID: "dev-mac",
            deviceName: "MacBook Pro",
            kind: .commitDelete,
            itemCount: 4,
            freedBytes: 180_000_000,
            detail: "清理 4 个视频"
        )

        var iphone = Ledger(batchSize: 15, preferencesUpdatedAt: 100)
        iphone.recordDeviceDelta(
            deviceID: "dev-iphone",
            deviceName: "Hurley 的 iPhone",
            platform: "iPhone",
            deletedPhotos: 10,
            freedBytes: 45_000_000,
            completedGroups: 2,
            at: Date(timeIntervalSince1970: 100)
        )
        iphone.recordItemState("cloud:A", state: .kept, at: 100)
        iphone.recordItemState("cloud:B", state: .pending, at: 100)
        iphone.appendLog(log1)

        var mac = Ledger(batchSize: 20, hasConfirmedDeletionOnce: true, preferencesUpdatedAt: 200)
        mac.recordDeviceDelta(
            deviceID: "dev-mac",
            deviceName: "MacBook Pro",
            platform: "Mac",
            deletedVideos: 4,
            freedBytes: 180_000_000,
            completedGroups: 1,
            at: Date(timeIntervalSince1970: 200)
        )
        mac.recordItemState("cloud:B", state: .restored, at: 200)
        mac.recordItemState("cloud:C", state: .kept, at: 150)
        mac.appendLog(log2)

        // Commutative multi-device merge
        let mergedA = iphone.merged(with: mac)
        let mergedB = mac.merged(with: iphone)

        for merged in [mergedA, mergedB] {
            XCTAssertEqual(merged.deletedPhotoCount, 10)
            XCTAssertEqual(merged.deletedVideoCount, 4)
            XCTAssertEqual(merged.totalDeletedCount, 14)
            XCTAssertEqual(merged.freedBytes, 225_000_000)
            XCTAssertEqual(merged.completedGroups, 3)
            XCTAssertEqual(merged.deviceStats.count, 2)
            XCTAssertEqual(merged.batchSize, 20)
            XCTAssertTrue(merged.hasConfirmedDeletionOnce)
            XCTAssertEqual(merged.itemRecords["cloud:A"]?.state, .kept)
            XCTAssertEqual(merged.itemRecords["cloud:B"]?.state, .restored)
            XCTAssertEqual(merged.itemRecords["cloud:C"]?.state, .kept)
            XCTAssertEqual(merged.operationLogs.count, 2)
            XCTAssertEqual(merged.operationLogs.first?.id, log2.id)
        }

        // Idempotent re-merge never double-counts stats or duplicates logs
        let remerged = mergedA.merged(with: mac).merged(with: iphone)
        XCTAssertEqual(remerged.deletedPhotoCount, 10)
        XCTAssertEqual(remerged.deletedVideoCount, 4)
        XCTAssertEqual(remerged.freedBytes, 225_000_000)
        XCTAssertEqual(remerged.completedGroups, 3)
        XCTAssertEqual(remerged.operationLogs.count, 2)

        // Reset epoch clears older .kept items while keeping cumulative stats
        let resetRemote = Ledger(resetEpoch: 300)
        let afterReset = remerged.merged(with: resetRemote)
        XCTAssertNil(afterReset.itemRecords["cloud:A"])
        XCTAssertNil(afterReset.itemRecords["cloud:C"])
        XCTAssertEqual(afterReset.deletedPhotoCount, 10)
        XCTAssertEqual(afterReset.freedBytes, 225_000_000)
    }

    @MainActor func testCloudPayloadCodecAndLibraryImportMerge() async throws {
        let store = Library()
        store.showDemo()
        await store.perform(.trash, on: "demoVideo0")
        await store.commitDeletion(["demoVideo0"])
        XCTAssertEqual(store.ledger.deletedVideoCount, 1)
        let localFreed = store.ledger.freedBytes
        XCTAssertGreaterThan(localFreed, 0)

        var remote = Ledger(batchSize: 25, hasConfirmedDeletionOnce: true, preferencesUpdatedAt: Date.now.timeIntervalSince1970 + 60)
        remote.recordDeviceDelta(
            deviceID: "remote-ipad",
            deviceName: "Hurley 的 iPad",
            platform: "iPad",
            deletedPhotos: 3,
            freedBytes: 12_000_000,
            completedGroups: 2
        )
        remote.recordItemState("demo:sample2", state: .kept, at: Date.now.timeIntervalSince1970)
        remote.appendLog(OperationLogEntry(
            deviceID: "remote-ipad",
            deviceName: "Hurley 的 iPad",
            kind: .completeGroup,
            itemCount: 10,
            detail: "保留 10 张照片"
        ))

        // Verify compressed & JSON round-trips
        let compressed = try CloudPayloadCodec.encodeCompressed(remote)
        let fromCompressed = try CloudPayloadCodec.decodeCompressedOrJSON(compressed)
        XCTAssertEqual(fromCompressed.deletedPhotoCount, 3)
        XCTAssertEqual(fromCompressed.deviceStats["remote-ipad"]?.freedBytes, 12_000_000)

        let jsonData = try CloudPayloadCodec.encodeJSON(remote, pretty: true)
        let summary = try store.importAndMergeSyncData(jsonData)

        XCTAssertEqual(summary.deviceCount, 2)
        XCTAssertEqual(store.ledger.deletedPhotoCount, 3)
        XCTAssertEqual(store.ledger.deletedVideoCount, 1)
        XCTAssertEqual(store.ledger.totalDeletedCount, 4)
        XCTAssertEqual(store.ledger.freedBytes, localFreed + 12_000_000)
        XCTAssertEqual(store.batchSize, 25)
        XCTAssertTrue(store.ledger.kept.contains("sample2"))
        XCTAssertGreaterThanOrEqual(store.ledger.operationLogs.count, 2)

        // Compact payload for iCloud KVS fits cleanly under 60 KB
        var huge = Ledger()
        for i in 0..<500 {
            huge.recordItemState("cloud:item-\(i)", state: .kept, at: Double(i))
        }
        let kvsData = try CloudPayloadCodec.encodeCompressed(huge.compactForKeyValueStore())
        XCTAssertLessThan(kvsData.count, 60_000)
    }
}
