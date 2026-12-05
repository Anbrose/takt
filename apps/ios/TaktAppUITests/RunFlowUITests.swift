import XCTest

/// 返回 of the screen on top: covered screens keep theirs in the tree, off to the left. Waits until a push or pop
/// has settled (one 返回 on screen).
func tapBack(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    let backs = app.buttons.matching(NSPredicate(format: "label == %@", "返回"))
    let shown = NSPredicate { _, _ in backs.allElementsBoundByIndex.filter { $0.isHittable }.count == 1 }
    let e = XCTNSPredicateExpectation(predicate: shown, object: nil)
    XCTAssertEqual(XCTWaiter().wait(for: [e], timeout: 10), .completed, "a 返回 to tap", file: file, line: line)
    backs.allElementsBoundByIndex.first { $0.isHittable }?.tap()
}

/// 开始 → 执行: start a run of 日本旅行 (in-memory demo data: 大阪 6 steps, 东京 5, 北海道 3), work through it on
/// the timeline, skip stages in the run's list, finish it, and find it on the 进行中 list.
final class RunFlowUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-skip-splash", "-demo"]
    }

    private func launch(theme: String? = nil) {
        if let theme { app.launchArguments += ["-theme", theme] }
        app.launch()
        openTrip(app)
    }

    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }
    private func row(_ name: String) -> XCUIElement { any("row.\(name)") }

    private func snap(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func gone(_ e: XCUIElement, timeout: TimeInterval = 3) -> Bool {
        let p = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: e)
        return XCTWaiter().wait(for: [p], timeout: timeout) == .completed
    }

    /// The step anchored on the timeline is `name`, with `progress` (done / total) in the header.
    private func expectCurrent(_ name: String, _ progress: String, file: StaticString = #filePath, line: UInt = #line) {
        let current = any("step.current")
        let p = expectation(for: NSPredicate(format: "label == %@", name), evaluatedWith: current)
        XCTAssertEqual(XCTWaiter().wait(for: [p], timeout: 3), .completed, "current step \(name)", file: file, line: line)
        let header = any("run.progress")
        let q = expectation(for: NSPredicate(format: "label == %@", progress), evaluatedWith: header)
        XCTAssertEqual(XCTWaiter().wait(for: [q], timeout: 3), .completed, "progress \(progress)", file: file, line: line)
    }

    private func startRun() {
        app.buttons["开始"].firstMatch.tap()
        let go = any("start.confirm")
        XCTAssertTrue(go.waitForExistence(timeout: 3))
        snap("开始")
        go.tap()
        XCTAssertTrue(any("step.current").waitForExistence(timeout: 5), "the new run opens on its timeline")
    }

    func testStartCompleteSkipPreviousFinish() {
        launch()
        startRun()
        expectCurrent("大阪城天守阁", "0 / 14")
        snap("执行")

        app.buttons["完成"].tap()
        expectCurrent("日本环球影城", "1 / 14")
        app.buttons["跳过"].tap()
        expectCurrent("道顿堀", "2 / 14")
        snap("执行 · 跳过之后")

        // 上一项 passes over the skipped step.
        app.buttons["上一项"].tap()
        expectCurrent("大阪城天守阁", "1 / 14")

        // The run's own list: skip 东京 and 北海道 whole.
        app.buttons["编辑"].tap()
        XCTAssertTrue(row("东京").waitForExistence(timeout: 5))
        for stage in ["东京", "北海道"] {
            row(stage).swipeLeft()
            let skip = app.buttons["跳过：\(stage)"]
            XCTAssertTrue(skip.waitForExistence(timeout: 2))
            skip.tap()
            XCTAssertTrue(gone(skip))
        }
        XCTAssertEqual(row("东京").value as? String, "已跳过")
        snap("执行 · 编辑")

        // A step added in the run can be deleted (删除 → 确认删除); copied ones only offer 跳过.
        // The project's own (hidden, covered) + is in the tree too.
        app.buttons.matching(NSPredicate(format: "label == %@", "新建")).allElementsBoundByIndex.first { $0.isHittable }?.tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText("临时")
        app.buttons["添加"].tap()
        XCTAssertTrue(row("临时").waitForExistence(timeout: 3))
        row("临时").swipeLeft()
        let delete = app.buttons["删除：临时"]
        XCTAssertTrue(delete.waitForExistence(timeout: 2))
        delete.tap()
        let confirm = app.buttons["确认删除：临时"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 2))
        confirm.tap()
        XCTAssertTrue(gone(row("临时")))
        tapBack(app)
        expectCurrent("大阪城天守阁", "9 / 14")

        for (i, name) in ["大阪城天守阁", "道顿堀", "海游馆", "梅田蓝天大厦空中庭园", "通天阁"].enumerated() {
            expectCurrent(name, "\(9 + i) / 14")
            app.buttons["完成"].tap()
        }
        XCTAssertTrue(app.staticTexts["全部完成"].waitForExistence(timeout: 3))
        XCTAssertEqual(any("run.progress").label, "14 / 14")
        XCTAssertTrue(gone(any("step.current")), "a finished run has no current step")
        XCTAssertTrue(gone(app.buttons["编辑"]), "a finished run is read-only")
        snap("全部完成")

        // 上一项 reopens it.
        app.buttons["上一项"].tap()
        expectCurrent("通天阁", "13 / 14")
        app.buttons["完成"].tap()
        XCTAssertTrue(app.staticTexts["全部完成"].waitForExistence(timeout: 3))

        // Back on the project: the run sits under 进行中, finished.
        tapBack(app)
        let done = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'run.日本旅行'")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 3))
        XCTAssertEqual(done.value as? String, "已完成")
        snap("进行中")
    }

    func testDeleteARunAsksFirst() {
        launch()
        startRun()
        tapBack(app)
        let tab = app.buttons["进行中"]
        XCTAssertTrue(tab.waitForExistence(timeout: 3))
        XCTAssertEqual(tab.value as? String, "1")
        let run = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'run.日本旅行'")).firstMatch
        XCTAssertTrue(run.waitForExistence(timeout: 3))
        snap("进行中 · 列表")

        run.swipeLeft()
        let delete = app.buttons["删除"]
        XCTAssertTrue(delete.waitForExistence(timeout: 2))
        delete.tap()
        let confirm = app.buttons["确认删除"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 2))
        snap("进行中 · 确认删除")
        confirm.tap()
        XCTAssertTrue(gone(run))
        let none = expectation(for: NSPredicate(format: "value == '0'"), evaluatedWith: tab)
        wait(for: [none], timeout: 3)
    }

    /// The timeline and 进行中 in dark mode (screenshots).
    func testRunScreensDark() {
        launch(theme: "dark")
        startRun()
        app.buttons["完成"].tap()
        expectCurrent("日本环球影城", "1 / 14")
        app.buttons["跳过"].tap()
        expectCurrent("道顿堀", "2 / 14")
        snap("执行 · 深色")
        tapBack(app)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'run.日本旅行'")).firstMatch
            .waitForExistence(timeout: 3))
        snap("进行中 · 深色")
    }
}
