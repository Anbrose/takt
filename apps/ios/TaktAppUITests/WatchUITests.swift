import XCTest

/// 监测: turning a task's watch on in 编辑任务, and reading what was collected (消息). Watches live on runs only.
/// `-demoWatchItem` seeds the demo data with a run of 日本旅行 whose 大阪 › 道顿堀 is watched and found one unseen item.
final class WatchUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-skip-splash", "-demo", "-demoWatchItem"]
        app.launch()
    }

    private func row(_ name: String) -> XCUIElement { app.descendants(matching: .any)["row.\(name)"] }
    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    private func snap(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private var demoRun: XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'run.日本旅行'")).firstMatch
    }

    /// 进行中 › the demo run › 编辑: the run's own task list.
    private func openRunList() {
        app.buttons["进行中"].tap()
        XCTAssertTrue(demoRun.waitForExistence(timeout: 3))
        demoRun.tap()
        let edit = app.buttons["编辑"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        XCTAssertTrue(app.buttons["进入 大阪，6 项"].waitForExistence(timeout: 5))
    }

    private func enterOsaka() {
        let open = app.buttons["进入 大阪，6 项"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        XCTAssertTrue(row("海游馆").waitForExistence(timeout: 5))
    }

    private func gone(_ e: XCUIElement, timeout: TimeInterval = 3) -> Bool {
        let p = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: e)
        return XCTWaiter().wait(for: [p], timeout: timeout) == .completed
    }

    func testTurnOnWatchInEditSheet() {
        openTrip(app)
        openRunList()
        enterOsaka()

        app.buttons["编辑：海游馆"].tap()
        let sw = any("watch.switch")
        XCTAssertTrue(sw.waitForExistence(timeout: 3))
        XCTAssertFalse(sw.isEnabled, "no 开始时间 → the switch is off limits")
        snap("编辑任务 · 无开始时间")

        app.buttons["开始时间"].tap()
        XCTAssertTrue(sw.isEnabled)
        sw.tap()

        let day = app.buttons["1天"]
        XCTAssertTrue(day.waitForExistence(timeout: 2))
        day.tap()
        XCTAssertTrue(day.isSelected)
        XCTAssertTrue(app.buttons["删除 天气"].exists, "presets include 天气")

        app.buttons["添加关键词"].tap()
        let field = any("watch.keyword")
        XCTAssertTrue(field.waitForExistence(timeout: 2))
        let focused = expectation(for: NSPredicate(format: "hasKeyboardFocus == true"), evaluatedWith: field)
        wait(for: [focused], timeout: 2)
        // Return only once the letters are in: in one typeText the keyboard can deliver "\n" before them.
        field.typeText("ABC")
        let typed = expectation(for: NSPredicate(format: "value == 'ABC'"), evaluatedWith: field)
        wait(for: [typed], timeout: 3)
        field.typeText("\n")
        XCTAssertTrue(app.buttons["删除 ABC"].waitForExistence(timeout: 2))
        snap("编辑任务 · 监测")

        app.buttons["保存"].tap()
        XCTAssertTrue(gone(sw), "the sheet closes")
        XCTAssertFalse(row("海游馆").buttons.matching(NSPredicate(format: "label ENDSWITH '条新消息'")).firstMatch.exists,
                       "watching, nothing new → no badge")
        XCTAssertFalse(row("海游馆").descendants(matching: .any)["监测已暂停"].exists)

        // Saved: open again and it is on, with ABC.
        app.buttons["编辑：海游馆"].tap()
        XCTAssertTrue(sw.waitForExistence(timeout: 3))
        XCTAssertEqual(sw.value as? String, "1")
        XCTAssertTrue(app.buttons["删除 ABC"].exists)
    }

    func testNewsBadgeOpensMessagesAndClears() {
        let trip = app.buttons["project.日本旅行"]
        XCTAssertTrue(trip.waitForExistence(timeout: 5))
        XCTAssertEqual(trip.value as? String, "有新消息", "the Project card has a dot")
        snap("Project 列表 · 圆点")
        openTrip(app)
        app.buttons["进行中"].tap()
        XCTAssertTrue(demoRun.waitForExistence(timeout: 3))
        XCTAssertTrue((demoRun.value as? String ?? "").hasSuffix("有新消息"), "the run has a dot")
        openRunList()

        XCTAssertTrue(row("大阪").descendants(matching: .any)["有新消息"].waitForExistence(timeout: 3),
                      "parent row: news below")
        snap("规划列表 · 下面有新消息")
        enterOsaka()

        let pill = app.buttons["1 条新消息"]
        XCTAssertTrue(pill.waitForExistence(timeout: 3))
        snap("规划列表 · 新消息")
        pill.tap()

        XCTAssertTrue(app.staticTexts["道顿堀"].waitForExistence(timeout: 3), "消息 title is the task")
        let item = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "道顿堀戎桥周边 12 月 20 日晚举行跨年倒数活动")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 3), "the collected item")
        snap("消息")

        app.buttons["watch.back"].tap()
        XCTAssertTrue(row("道顿堀").waitForExistence(timeout: 3))
        XCTAssertTrue(gone(pill), "seen → badge gone")

        tapBack(app)
        XCTAssertTrue(row("大阪").waitForExistence(timeout: 3))
        XCTAssertTrue(gone(row("大阪").descendants(matching: .any)["有新消息"]), "parent dot gone")

        tapBack(app) // the run's list → its timeline
        XCTAssertTrue(gone(row("大阪")))
        tapBack(app) // → 进行中
        XCTAssertTrue(demoRun.waitForExistence(timeout: 3))
        let read = expectation(for: NSPredicate(format: "NOT (value ENDSWITH '有新消息')"), evaluatedWith: demoRun)
        wait(for: [read], timeout: 3)

        tapBack(app)
        XCTAssertTrue(trip.waitForExistence(timeout: 3))
        let cleared = expectation(for: NSPredicate(format: "value == ''"), evaluatedWith: trip)
        wait(for: [cleared], timeout: 3)
    }

    /// 订阅 from the menu: the watched task with its level path; tap reads 消息, swipe stops it after confirming.
    func testSubscriptionsListsOpensAndStops() {
        let menu = any("fab.menu")
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        let item = any("menu.subscriptions")
        XCTAssertTrue(item.waitForExistence(timeout: 2))
        item.tap()

        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '道顿堀，大阪'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 3), "the watched task, with 大阪 as its path")
        XCTAssertTrue(row.label.contains("1 条新消息"))
        snap("订阅")

        row.tap()
        XCTAssertTrue(app.staticTexts["道顿堀"].waitForExistence(timeout: 3), "消息 of that task")
        app.buttons["watch.back"].tap()
        let seen = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '道顿堀，大阪' AND NOT label CONTAINS '新消息'")).firstMatch
        XCTAssertTrue(seen.waitForExistence(timeout: 3), "seen → count gone")

        seen.swipeLeft()
        app.buttons["停止"].firstMatch.tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label == '停止'")).element(boundBy: 0)
        XCTAssertTrue(app.staticTexts["已收集的消息会一起删除"].waitForExistence(timeout: 2))
        snap("订阅 · 确认停止")
        confirm.tap()
        XCTAssertTrue(gone(seen), "stopped → row gone")
    }
}
