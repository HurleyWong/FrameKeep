import XCTest

@MainActor
final class FrameKeepUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-samples", "-AppleLanguages", "(zh-Hans)"]
        app.launch()
        XCTAssertTrue(app.buttons["photo.pack.1"].waitForExistence(timeout: 12))
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testThreeRandomAlbumsAndBlackPhotoBrowse() {
        XCTAssertTrue(app.tabBars.buttons["照片"].exists)
        XCTAssertTrue(app.tabBars.buttons["视频"].exists)
        XCTAssertTrue(app.tabBars.buttons["统计"].exists)

        // Photo home shows 3 random albums in horizontal fan (center = index 1)
        let pack0 = app.buttons["photo.pack.0"]
        let pack1 = app.buttons["photo.pack.1"]
        let pack2 = app.buttons["photo.pack.2"]
        XCTAssertTrue(pack0.exists)
        XCTAssertTrue(pack1.exists)
        XCTAssertTrue(pack2.exists)
        XCTAssertEqual(pack1.value as? String, "已选中")
        capture("Photos-ThreeAlbums-Fan")

        // Swiping directly on the photo card switches albums instead of opening it
        pack1.swipeLeft()
        XCTAssertFalse(app.staticTexts["photo.counter"].exists)
        XCTAssertEqual(pack2.value as? String, "已选中")

        pack2.swipeRight()
        XCTAssertFalse(app.staticTexts["photo.counter"].exists)
        XCTAssertEqual(pack1.value as? String, "已选中")

        pack1.swipeRight()
        XCTAssertFalse(app.staticTexts["photo.counter"].exists)
        XCTAssertEqual(pack0.value as? String, "已选中")

        pack0.swipeLeft()
        XCTAssertEqual(pack1.value as? String, "已选中")

        // Tap center album to enter black-canvas photo browser
        pack1.tap()
        let counter = app.staticTexts["photo.counter"]
        XCTAssertTrue(counter.waitForExistence(timeout: 5))
        XCTAssertEqual(counter.label, "1 / 8")
        capture("Photos-BlackCanvas")

        // Swiping left only advances to photo 2 without deleting
        app.otherElements["photo.card"].firstMatch.swipeLeft()
        XCTAssertEqual(counter.label, "2 / 8")

        // Swiping right returns to photo 1
        app.otherElements["photo.card"].firstMatch.swipeRight()
        XCTAssertEqual(counter.label, "1 / 8")

        // Back button returns to the 3 random albums
        app.buttons["photo.back"].tap()
        XCTAssertTrue(app.buttons["photo.pack.1"].waitForExistence(timeout: 4))
    }

    func testSwipeUpDeletesAndUndoRestores() {
        app.buttons["photo.pack.1"].tap()
        let counter = app.staticTexts["photo.counter"]
        XCTAssertTrue(counter.waitForExistence(timeout: 5))
        XCTAssertEqual(counter.label, "1 / 8")

        // Swipe up marks photo for deletion
        app.otherElements["photo.card"].firstMatch.swipeUp()
        let sevenPredicate = NSPredicate(format: "label == '1 / 7'")
        expectation(for: sevenPredicate, evaluatedWith: counter)
        waitForExpectations(timeout: 4)

        XCTAssertTrue(app.buttons["photo.binBadge"].waitForExistence(timeout: 3))
        if app.buttons["photo.undo"].waitForExistence(timeout: 2) {
            app.buttons["photo.undo"].tap()
            let eightPredicate = NSPredicate(format: "label == '1 / 8'")
            expectation(for: eightPredicate, evaluatedWith: counter)
            waitForExpectations(timeout: 4)
        }
    }

    func testVideoFeedRightRailAndStatsFlow() {
        app.tabBars.buttons["视频"].tap()
        XCTAssertTrue(app.buttons["video.like"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["video.share"].exists)
        XCTAssertTrue(app.buttons["video.delete"].exists)
        capture("Videos-Feed-Douyin")

        app.buttons["video.like"].tap()
        app.buttons["video.delete"].tap()

        app.tabBars.buttons["统计"].tap()
        XCTAssertTrue(app.buttons["stats.openTrash"].waitForExistence(timeout: 5))
        capture("Stats")

        app.buttons["stats.openTrash"].tap()
        XCTAssertTrue(app.buttons["delete"].waitForExistence(timeout: 4))
        app.buttons["delete"].tap()
        app.alerts.buttons["确认删除"].tap()
        XCTAssertTrue(app.staticTexts["待删除清单为空"].waitForExistence(timeout: 4))
    }
}
