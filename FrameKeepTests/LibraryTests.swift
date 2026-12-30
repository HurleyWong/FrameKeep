import XCTest
@testable import FrameKeep

final class LibraryTests: XCTestCase {
    func testSwipesRequireADominantDirectionAndThreshold() {
        XCTAssertEqual(Swipe.resolve(x: -110, y: 3, threshold: 70), .trash)
        XCTAssertEqual(Swipe.resolve(x: 110, y: 3, threshold: 70), .keep)
        XCTAssertEqual(Swipe.resolve(x: 5, y: -75, threshold: 70), .skip)
        XCTAssertNil(Swipe.resolve(x: 5, y: 121, threshold: 70))
        XCTAssertNil(Swipe.resolve(x: -60, y: -43, threshold: 70))
        XCTAssertNil(Swipe.resolve(x: -80, y: -80, threshold: 70))
    }

    func testProgressRoundTripAndLimitedAccess() throws {
        let before = Ledger(kept: ["A", "B"], pending: ["B", "C"])
        let after = try JSONDecoder().decode(Ledger.self, from: JSONEncoder().encode(before))
        XCTAssertEqual(after, before)
        XCTAssertEqual(after.reviewed.count, 3)
        XCTAssertEqual(after.confirmed(["A", "B", "C", "D"], accessible: ["A", "B"]), ["B"])
        XCTAssertEqual(after.pending, ["B", "C"])
    }

    @MainActor func testStagingAndUndoPreserveKeptState() async {
        let store = Library()
        store.showDemo()
        await store.perform(.keep, on: "sample0")
        await store.perform(.trash, on: "sample0")
        XCTAssertEqual(store.bin.count, 1)
        XCTAssertEqual(store.items.count, 8)
        XCTAssertEqual(store.reviewedCount, 1)
        await store.undo()
        XCTAssertTrue(store.bin.isEmpty)
        XCTAssertTrue(store.ledger.kept.contains("sample0"))
        await store.undo()
        XCTAssertEqual(store.reviewedCount, 0)
    }

    @MainActor func testOnlyConfirmedItemsAreDeleted() async {
        let store = Library()
        store.showDemo()
        await store.perform(.trash, on: "sample0")
        await store.perform(.trash, on: "sample2")
        await store.commitDeletion(["sample0", "sample1"])
        XCTAssertEqual(store.items.count, 8)
        store.restore(["sample0"])
        await store.commitDeletion(["sample2"])
        XCTAssertEqual(store.items.count, 7)
        XCTAssertTrue(store.bin.isEmpty)
        XCTAssertNotNil(store.index["sample0"])
        XCTAssertFalse(store.favorites.contains("sample2"))
        XCTAssertFalse(store.albums.contains { $0.members.contains("sample2") })
        XCTAssertFalse(store.canUndo)
    }

    @MainActor func testFileThenUndoDoesNotRemoveOriginalMembership() async throws {
        let store = Library()
        store.showDemo()
        let album = try XCTUnwrap(store.albums.first)
        await store.perform(.file(album.id), on: "sample3")
        XCTAssertFalse(store.canUndo)
        await store.perform(.file(album.id), on: "sample0")
        XCTAssertTrue(store.albums[0].members.contains("sample0"))
        XCTAssertTrue(store.ledger.kept.contains("sample0"))
        await store.undo()
        XCTAssertEqual(album.members, store.albums[0].members)
        XCTAssertTrue(store.matching(.unfiled).contains { $0.id == "sample0" })
    }

    @MainActor func testFavoriteIsIndependentAndUndoable() async {
        let store = Library()
        store.showDemo()
        await store.perform(.favorite(true), on: "sample0")
        XCTAssertEqual(store.matching(.favorites).count, 3)
        XCTAssertEqual(store.reviewedCount, 0)
        await store.undo()
        XCTAssertEqual(store.matching(.favorites).count, 2)
    }

    @MainActor func testDayNeighborsAndReset() async throws {
        let store = Library()
        store.showDemo()
        let first = try XCTUnwrap(store.items.first)
        XCTAssertEqual(store.day(of: first).count, 2)
        XCTAssertEqual(store.neighbors(of: first).first?.id, "sample1")
        await store.perform(.trash, on: "sample1")
        XCTAssertEqual(store.day(of: first).count, 1)
        await store.perform(.keep, on: first.id)
        store.resetProgress()
        XCTAssertTrue(store.ledger.kept.isEmpty)
        XCTAssertEqual(store.bin.count, 1)
    }

    @MainActor func testRecentScopeAndNewAlbum() async throws {
        let store = Library()
        store.showDemo()
        XCTAssertEqual(store.matching(.recent).count, 3)
        await store.create("   ")
        XCTAssertEqual(store.albums.count, 4)
        await store.create("  新相簿  ")
        let first = try XCTUnwrap(store.albums.first)
        XCTAssertEqual(first.name, "新相簿")
        await store.perform(.file(first.id), on: "sample1")
        XCTAssertEqual(store.albums.first?.cover, "sample1")
        store.showDemo()
        XCTAssertTrue(store.ledger.reviewed.isEmpty)
        XCTAssertEqual(store.albums.count, 4)
    }
}
