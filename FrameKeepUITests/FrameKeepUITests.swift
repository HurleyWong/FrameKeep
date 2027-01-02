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

    private func tabButton(_ title: String) -> XCUIElement {
        let classic = app.tabBars.buttons[title]
        if classic.exists { return classic }
        return app.buttons[title].firstMatch
    }

    func testThreeRandomAlbumsAndBlackPhotoBrowse() {
        XCTAssertTrue(tabButton("照片").exists)
        XCTAssertTrue(tabButton("视频").exists)
        XCTAssertTrue(tabButton("统计").exists)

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

        // Custom album photo count picker (default 10 -> 15)
        let batchSizeBtn = app.buttons["photo.batchSizeButton"]
        XCTAssertTrue(batchSizeBtn.waitForExistence(timeout: 4))
        XCTAssertTrue(batchSizeBtn.label.contains("10"))
        batchSizeBtn.tap()
        XCTAssertTrue(app.buttons["batchSize.preset.15"].waitForExistence(timeout: 4))
        capture("BatchSizeSheet")
        app.buttons["batchSize.preset.15"].tap()
        app.buttons["batchSize.confirm"].tap()
        XCTAssertTrue(batchSizeBtn.waitForExistence(timeout: 4))
        XCTAssertTrue(batchSizeBtn.label.contains("15"), batchSizeBtn.label)

        // Tap center album to enter black-canvas photo browser
        pack1.tap()
        let counter = app.staticTexts["photo.counter"]
        XCTAssertTrue(counter.waitForExistence(timeout: 5))
        XCTAssertEqual(counter.label, "1 / 8")
        capture("Photos-BlackCanvas")

        // View shooting location on map sheet
        let locationBtn = app.buttons["photo.locationButton"]
        XCTAssertTrue(locationBtn.waitForExistence(timeout: 4))
        locationBtn.tap()
        XCTAssertTrue(app.staticTexts["location.placeName"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["location.openMaps"].exists)
        capture("PhotoLocationSheet")
        app.buttons["location.close"].tap()
        XCTAssertTrue(counter.waitForExistence(timeout: 4))

        // Direct zoom on the photo without entering any separate detail view
        let photoCard = app.otherElements["photo.card"].firstMatch
        XCTAssertEqual(photoCard.value as? String, "原始大小")
        photoCard.doubleTap()
        let zoomedPred = NSPredicate(format: "value == '已缩放'")
        expectation(for: zoomedPred, evaluatedWith: photoCard)
        waitForExpectations(timeout: 4)
        capture("Photos-DirectZoom")
        photoCard.doubleTap()
        let resetPred = NSPredicate(format: "value == '原始大小'")
        expectation(for: resetPred, evaluatedWith: photoCard)
        waitForExpectations(timeout: 4)

        // Swiping left only advances to photo 2 without deleting
        photoCard.swipeLeft()
        let twoPred = NSPredicate(format: "label == '2 / 8'")
        expectation(for: twoPred, evaluatedWith: counter)
        waitForExpectations(timeout: 4)

        // Swiping right returns to photo 1
        app.otherElements["photo.card"].firstMatch.swipeRight()
        let onePred = NSPredicate(format: "label == '1 / 8'")
        expectation(for: onePred, evaluatedWith: counter)
        waitForExpectations(timeout: 4)

        // Locate the animated GIF sample in the 8-photo pack and verify inline playback (no detail modal)
        var foundGif = app.buttons["photo.gifBadge"].exists
        for _ in 0..<7 where !foundGif {
            app.otherElements["photo.card"].firstMatch.swipeLeft()
            if app.buttons["photo.gifBadge"].waitForExistence(timeout: 1.2) {
                foundGif = true
                break
            }
        }
        XCTAssertTrue(foundGif, "Expected animated GIF badge in demo pack")
        let gifBadge = app.buttons["photo.gifBadge"]
        gifBadge.tap()
        let playingPred = NSPredicate(format: "label == '停止播放'")
        expectation(for: playingPred, evaluatedWith: gifBadge)
        waitForExpectations(timeout: 4)
        XCTAssertTrue(counter.exists, "GIF should play inline inside photo browser without opening a modal")
        capture("Photos-GIF-InlinePlaying")
        gifBadge.tap()

        // Long-pressing GIF also stays inline without opening any modal
        app.otherElements["photo.card"].firstMatch.press(forDuration: 0.55)
        XCTAssertTrue(counter.exists)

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
        tabButton("视频").tap()
        XCTAssertTrue(app.buttons["video.like"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["video.share"].exists)
        XCTAssertTrue(app.buttons["video.delete"].exists)
        XCTAssertTrue(app.buttons["video.locationButton"].waitForExistence(timeout: 4))
        capture("Videos-Feed-Douyin")

        // Verify shooting location sheet from video feed as well
        app.buttons["video.locationButton"].tap()
        XCTAssertTrue(app.staticTexts["location.placeName"].waitForExistence(timeout: 5))
        app.buttons["location.close"].tap()
        XCTAssertTrue(app.buttons["video.like"].waitForExistence(timeout: 4))

        app.buttons["video.like"].tap()
        app.buttons["video.delete"].tap()

        tabButton("统计").tap()
        XCTAssertTrue(app.buttons["stats.openTrash"].waitForExistence(timeout: 5))
        capture("Stats")

        // First deletion MUST show in-app confirmation prompt
        app.buttons["stats.openTrash"].tap()
        XCTAssertTrue(app.buttons["delete"].waitForExistence(timeout: 4))
        app.buttons["delete"].tap()
        XCTAssertTrue(app.alerts.buttons["确认删除"].waitForExistence(timeout: 4))
        app.alerts.buttons["确认删除"].tap()
        XCTAssertTrue(app.staticTexts["待删除清单为空"].waitForExistence(timeout: 4))
        app.buttons["bin.close"].tap()

        // Second deletion MUST skip the in-app confirmation alert completely
        tabButton("视频").tap()
        XCTAssertTrue(app.buttons["video.delete"].waitForExistence(timeout: 5))
        app.buttons["video.delete"].tap()

        tabButton("统计").tap()
        XCTAssertTrue(app.buttons["stats.deleteAll"].waitForExistence(timeout: 5))
        app.buttons["stats.deleteAll"].tap()
        XCTAssertFalse(app.alerts.buttons["确认删除"].waitForExistence(timeout: 1.5))
        XCTAssertTrue(app.staticTexts["目前没有待删除的照片或视频。"].waitForExistence(timeout: 4))

        // Verify iCloud sync card and operation history sheet
        let syncDetailBtn = app.buttons["stats.openSyncDetail"]
        XCTAssertTrue(syncDetailBtn.waitForExistence(timeout: 4))
        syncDetailBtn.tap()
        XCTAssertTrue(app.switches["sync.toggle"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["sync.exportFile"].exists)
        XCTAssertTrue(app.buttons["sync.importFile"].exists)
        XCTAssertTrue(app.staticTexts["确认清理"].waitForExistence(timeout: 4))
        capture("CloudSyncSheet")
        app.buttons["sync.close"].tap()
    }
}
