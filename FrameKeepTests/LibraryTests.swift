import XCTest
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

        let full = Ledger(
            kept: ["A", "B"],
            pending: ["B", "C"],
            deletedPhotoCount: 12,
            deletedVideoCount: 3,
            freedBytes: 42_000_000,
            completedGroups: 5,
            photoSort: .oldestFirst,
            videoSort: .longestFirst,
            batchSize: 15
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
}
