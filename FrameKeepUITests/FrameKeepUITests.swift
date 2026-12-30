import XCTest

@MainActor
final class FrameKeepUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-samples", "-AppleLanguages", "(zh-Hans)"]
        app.launch()
        XCTAssertTrue(app.buttons["keep"].waitForExistence(timeout: 12))
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func verifyRemaining(_ number: Int) {
        let counter = app.staticTexts["remaining"]
        XCTAssertTrue(counter.waitForExistence(timeout: 4))
        XCTAssertTrue(counter.label.contains("还剩 \(number) 项"), counter.label)
    }

    func testSwipeUndoAndRestore() {
        verifyRemaining(8)
        capture("Deck")
        app.buttons["photo"].swipeRight()
        verifyRemaining(7)
        app.buttons["undo"].tap()
        verifyRemaining(8)
        app.buttons["photo"].swipeLeft()
        verifyRemaining(7)
        app.tabBars.buttons["待删除"].tap()
        app.buttons["selectAll"].tap()
        capture("Bin")
        app.buttons["restore"].tap()
        app.tabBars.buttons["整理"].tap()
        verifyRemaining(8)
    }

    func testReviewAndFile() {
        app.buttons["归入旅行"].tap()
        verifyRemaining(7)
        app.buttons["undo"].tap()
        verifyRemaining(8)
        app.tabBars.buttons["回顾"].tap()
        XCTAssertTrue(app.buttons["memories.shuffle"].waitForExistence(timeout: 4))
        capture("Memories")
        app.buttons["memories.shuffle"].tap()
        XCTAssertTrue(app.buttons["结束回顾"].waitForExistence(timeout: 4))
        app.buttons["skip"].firstMatch.tap()
        verifyRemaining(7)
        app.buttons["结束回顾"].tap()
        app.tabBars.buttons["相簿"].tap()
        XCTAssertTrue(app.staticTexts["我的相簿"].waitForExistence(timeout: 4))
        capture("Albums")
    }

    func testComparePreviewAndDeletionConfirmation() {
        app.buttons["对比相邻照片"].tap()
        XCTAssertTrue(app.navigationBars["对比相邻照片"].waitForExistence(timeout: 4))
        capture("Compare")
        app.buttons["完成"].firstMatch.tap()
        app.buttons["photo"].tap()
        XCTAssertTrue(app.buttons["关闭"].waitForExistence(timeout: 4))
        app.buttons["关闭"].tap()
        app.buttons["deck.trash"].tap()
        app.tabBars.buttons["待删除"].tap()
        app.buttons["selectAll"].tap()
        app.buttons["delete"].tap()
        app.alerts.buttons["取消"].tap()
        XCTAssertTrue(app.buttons["delete"].isEnabled)
        app.buttons["delete"].tap()
        app.alerts.buttons["确认删除"].tap()
        XCTAssertTrue(app.staticTexts["待删除清单为空"].waitForExistence(timeout: 4))
    }

    func testDayAndDoubleTapFavorite() {
        app.buttons["photo"].doubleTap()
        XCTAssertEqual(app.buttons["favorite"].label, "取消收藏")
        app.buttons["undo"].tap()
        XCTAssertEqual(app.buttons["favorite"].label, "收藏")
        app.buttons["deck.day"].tap()
        XCTAssertTrue(app.buttons["逐张整理 · 2 项"].waitForExistence(timeout: 5))
        capture("Day")
        app.buttons["完成"].firstMatch.tap()
        app.buttons["photo"].swipeUp()
        verifyRemaining(7)
    }
}
