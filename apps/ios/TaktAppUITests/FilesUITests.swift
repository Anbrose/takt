import XCTest

/// 文件 over the in-memory demo data with `-demoFiles`: a run of 日本旅行 from 12/20 and four drawn tickets, the newest
/// on the run's first step (大阪城天守阁).
final class FilesUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-skip-splash", "-demo", "-demoFiles"]
    }

    private func launch(theme: String? = nil) {
        if let theme { app.launchArguments += ["-theme", theme] }
        app.launch()
        openTrip(app)
    }

    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    private var tiles: XCUIElementQuery { app.descendants(matching: .any).matching(identifier: "file") }

    /// The 文件 button on the screen on top (a covered screen keeps its own in the tree, off to the left).
    private func tapFiles() {
        let all = app.buttons.matching(identifier: "files.open")
        let p = expectation(for: NSPredicate { _, _ in all.allElementsBoundByIndex.contains { $0.isHittable } }, evaluatedWith: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [p], timeout: 5), .completed)
        all.allElementsBoundByIndex.last { $0.isHittable }?.tap()
    }

    private func openFiles() {
        tapFiles()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 5))
    }

    private func snap(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func wait(_ e: XCUIElement, _ format: String, _ value: String, line: UInt = #line) {
        let p = expectation(for: NSPredicate(format: format, value), evaluatedWith: e)
        XCTAssertEqual(XCTWaiter().wait(for: [p], timeout: 5), .completed, "\(e.label) \(format) \(value)", line: line)
    }

    private func gone(_ e: XCUIElement) {
        let p = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: e)
        XCTAssertEqual(XCTWaiter().wait(for: [p], timeout: 5), .completed)
    }

    func testViewAttachDetachAndDelete() {
        launch()
        openFiles()
        XCTAssertEqual(tiles.count, 4)
        wait(tiles.element(boundBy: 0), "label == %@", "照片，大阪城天守阁")
        snap("文件")

        tiles.element(boundBy: 1).tap()
        XCTAssertTrue(any("viewer.photo").waitForExistence(timeout: 3))
        let step = any("viewer.step")
        XCTAssertTrue(step.waitForExistence(timeout: 3))
        snap("大图")
        step.tap()
        XCTAssertTrue(any("dock.step.道顿堀").waitForExistence(timeout: 3))
        snap("大图 · 步骤")
        any("dock.东京").tap()
        XCTAssertTrue(any("dock.step.浅草寺").waitForExistence(timeout: 3))
        any("dock.step.浅草寺").tap()
        wait(step, "label CONTAINS %@", "浅草寺")
        // The same step again takes it off.
        step.tap()
        XCTAssertTrue(any("dock.step.浅草寺").waitForExistence(timeout: 3))
        any("dock.step.浅草寺").tap()
        wait(step, "label CONTAINS %@", "步骤")

        any("viewer.delete").tap()
        wait(any("viewer.delete"), "label == %@", "确认删除")
        snap("大图 · 确认")
        any("viewer.delete").tap()
        gone(any("viewer.photo"))
        wait(tiles.element(boundBy: 0), "label == %@", "照片，大阪城天守阁")
        XCTAssertEqual(tiles.count, 3)

        any("files.add").tap()
        XCTAssertTrue(app.buttons["相册"].waitForExistence(timeout: 2))
        snap("添加")
        any("files.add").tap()
        tapBack(app)
        XCTAssertTrue(app.buttons["进入 大阪，6 项"].waitForExistence(timeout: 5))
    }

    func testLongPressPutsAPhotoOnAStep() throws {
        guard #available(iOS 18, *) else { throw XCTSkip("the drag needs iOS 18") }
        launch()
        openFiles()
        // The first drag only lifts the dock (released elsewhere, the photo goes back), to learn where the rows are.
        let tile = tiles.element(boundBy: 1)
        tile.press(forDuration: 0.5, thenDragTo: tiles.element(boundBy: 0), withVelocity: .slow, thenHoldForDuration: 0.2)
        gone(any("dock.step.日本环球影城"))
        XCTAssertEqual(tile.label, "照片")

        // The dock: 340 pt over the home indicator + 24; rows of 44 under one row of stages (one run: no run chips).
        let screen = app.windows.firstMatch.frame
        let from = tile.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let to = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
            dx: screen.midX, dy: screen.maxY - 34 - 24 - 340 + 16 + 52 + 44 + 22))
        from.press(forDuration: 0.5, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.4)
        wait(tile, "label == %@", "照片，日本环球影城")
        snap("拖到步骤之后")
    }

    func testTheCurrentStepShowsItsPhotos() {
        launch(theme: "dark")
        app.buttons["进行中"].tap()
        let run = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "run.")).firstMatch
        XCTAssertTrue(run.waitForExistence(timeout: 5))
        run.tap()
        XCTAssertTrue(any("step.current").waitForExistence(timeout: 5))
        let photo = any("strip.file")
        XCTAssertTrue(photo.waitForExistence(timeout: 3))
        snap("执行")
        photo.tap()
        XCTAssertTrue(any("viewer.close").waitForExistence(timeout: 3))
        snap("执行 · 大图")
        any("viewer.close").tap()
        gone(any("viewer.close"))
        app.buttons["完成"].tap()
        wait(any("step.current"), "label == %@", "日本环球影城")
        gone(photo)
        // From a run, 文件 opens the same project's photos.
        tapFiles()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 5))
        snap("文件 · 深色")
        tapBack(app)

        // 编辑任务 has them too.
        app.buttons["编辑"].tap()
        let open = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "进入 大阪")).firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        let edit = app.buttons["编辑：大阪城天守阁"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        XCTAssertTrue(app.buttons["添加文件"].waitForExistence(timeout: 5))
        XCTAssertTrue(any("strip.file").waitForExistence(timeout: 3))
        snap("编辑任务")
    }
}
