import XCTest

@MainActor
final class DayPageUITests: XCTestCase {
    private let original = "今天必须确认合同。今天必须提交设计稿。今天必须核对报价。顺路买咖啡豆。"

    override func setUpWithError() throws {
        continueAfterFailure = false
        #if !targetEnvironment(simulator)
        throw XCTSkip("请在 iOS 模拟器运行早页界面测试。")
        #endif
    }

    func testPriorityGatePrintPreviewAndRelaunch() throws {
        let app = try launchIsolatedApp()
        createPlan(in: app)
        let later = app.buttons["later.task.0"]
        assertState(later, "受限")
        later.tap()
        require(app.alerts["优先事项尚未完成"].buttons["好"]).tap()
        assertState(later, "受限")

        app.buttons["focus.task.0"].tap()
        assertState(app.buttons["focus.task.0"], "已完成")
        attach(app.screenshot(), "第一项优先事项已完成")
        openPrintPreview(in: app)
        attach(app.screenshot(), "单页打印预览")
        require(app.buttons["print.close"]).tap()
        assertState(app.buttons["focus.task.0"], "已完成")

        app.terminate()
        app.launch()
        assertState(app.buttons["focus.task.0"], "已完成")
        assertState(later, "受限")
        for index in 1...2 {
            let item = app.buttons["focus.task.\(index)"]
            assertState(item, "未完成")
            item.tap()
            assertState(item, "已完成")
        }
        assertState(later, "未完成")
        later.tap()
        assertState(later, "已完成")
        app.buttons["focus.task.0"].tap()
        assertState(app.buttons["focus.task.0"], "未完成")
        assertState(later, "已完成")
        later.tap()
        assertState(later, "受限")

        require(app.buttons["home.history"]).tap()
        historyRow(in: app).tap()
        require(app.buttons["focus.source"]).tap()
        assertSource(app, equals: original)
    }

    func testBlankEntryCannotCreateHistory() throws {
        let app = try launchIsolatedApp()
        app.buttons["home.write"].tap()
        let organize = require(app.buttons["entry.organize"])
        XCTAssertFalse(organize.isEnabled)
        let entry = require(app.textViews["entry.text"])
        entry.tap()
        entry.typeText("   ")
        XCTAssertFalse(organize.isEnabled)
        require(app.buttons["entry.cancel"]).tap()
        require(app.buttons["home.history"]).tap()
        require(app.staticTexts["暂无记录"])
    }

    func testSwapPriorityMovesTheCheckmarkWithTheTask() throws {
        let app = try launchIsolatedApp()
        createPlan(in: app)
        let first = app.buttons["focus.task.0"]
        let later = app.buttons["later.task.0"]
        let oldTitle = first.label
        let newTitle = later.label
        first.tap()
        assertState(first, "已完成")
        require(app.buttons["focus.edit"]).tap()
        require(app.buttons["editor.priority.later.0"]).tap()
        require(app.buttons[oldTitle]).tap()
        assertState(app.buttons["editor.priority.focus.0"], newTitle)
        require(app.buttons["editor.save"]).tap()
        assertState(first, "未完成")
        XCTAssertEqual(first.label, newTitle)
        assertState(later, "已完成")
        XCTAssertEqual(later.label, oldTitle)
    }

    func testTurningOffPriorityGateSurvivesRelaunch() throws {
        let app = try launchIsolatedApp()
        require(app.buttons["home.settings"]).tap()
        let toggle = require(app.switches.matching(identifier: "settings.strict").firstMatch)
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        require(app.buttons["settings.done"]).tap()
        require(app.buttons["home.write"])
        createPlan(in: app)
        assertState(app.buttons["later.task.0"], "未完成")
        app.terminate()
        app.launch()
        assertState(app.buttons["focus.task.0"], "未完成")
        let later = app.buttons["later.task.0"]
        assertState(later, "未完成")
        later.tap()
        assertState(later, "已完成")
    }

    func testCorrectionKeepsOriginalAndSurvivesRelaunch() throws {
        let app = try launchIsolatedApp()
        createPlan(in: app)
        require(app.buttons["focus.source"]).tap()
        assertSource(app, equals: original)
        require(app.buttons["source.correct"]).tap()
        let editor = require(app.textViews["source.editor"])
        let correction = "今天必须确认合同。今天必须核对新报价。"
        editor.tap()
        editor.typeKey("a", modifierFlags: .command)
        editor.typeText(correction)
        require(app.buttons["source.save"]).tap()
        assertSource(app, equals: correction)
        require(app.buttons["source.close"]).tap()
        require(app.buttons["focus.source"])

        app.terminate()
        app.launch()
        require(app.buttons["focus.source"]).tap()
        assertSource(app, equals: correction)
        require(app.buttons["source.showOriginal"]).tap()
        assertSource(app, equals: original)
        require(app.buttons["source.showCorrection"]).tap()
        assertSource(app, equals: correction)
    }

    func testRestoreTheSameRecordWithItsProgress() throws {
        let app = try launchIsolatedApp()
        createPlan(in: app)
        app.buttons["focus.task.1"].tap()
        assertState(app.buttons["focus.task.1"], "已完成")
        require(app.buttons["home.history"]).tap()
        let record = historyRow(in: app)
        let identifier = record.identifier
        record.swipeLeft()
        require(app.buttons["移到“最近删除”"]).tap()
        require(app.alerts["移到“最近删除”？"].buttons["移到“最近删除”"]).tap()
        let trash = require(app.buttons["history.trash"])
        XCTAssertFalse(app.buttons[identifier].exists)
        trash.tap()
        let restoreID = identifier.replacingOccurrences(of: "history.open.", with: "history.restore.")
        require(app.buttons[restoreID]).tap()
        require(app.buttons[identifier]).tap()
        assertState(app.buttons["focus.task.1"], "已完成")
        require(app.buttons["focus.source"]).tap()
        assertSource(app, equals: original)
    }

    func testPermanentDeleteCanBeCancelledAndConfirmed() throws {
        let app = try launchIsolatedApp()
        createPlan(in: app)
        require(app.buttons["home.history"]).tap()
        let row = historyRow(in: app)
        let restoreID = row.identifier.replacingOccurrences(of: "history.open.", with: "history.restore.")
        row.swipeLeft()
        require(app.buttons["移到“最近删除”"]).tap()
        require(app.alerts["移到“最近删除”？"].buttons["移到“最近删除”"]).tap()
        require(app.buttons["history.trash"]).tap()
        let restore = require(app.buttons[restoreID])
        let deleteID = restoreID.replacingOccurrences(of: "history.restore.", with: "history.deletePermanently.")
        restore.swipeLeft()
        require(app.buttons[deleteID]).tap()
        require(app.buttons["history.cancelDelete"]).tap()
        require(restore).swipeLeft()
        require(app.buttons[deleteID]).tap()
        require(app.buttons["history.confirmDelete"]).tap()
        XCTAssertTrue(restore.waitForNonExistence(timeout: 5))
        app.terminate()
        app.launch()
        require(app.buttons["home.history"]).tap()
        require(app.staticTexts["暂无记录"])
        XCTAssertFalse(app.buttons["history.trash"].exists)
    }

    func testMorningWalk() async throws {
        let app = try launchIsolatedApp()
        let text = "十点前把报价发给小林。中午确认周五的场地。下午交第一版设计稿。顺路买咖啡豆。今天路过花店，看到了向日葵。"
        try await capture("01 首页", in: app, showing: app.buttons["home.write"])
        enter(text, in: app)
        let organize = require(app.buttons["entry.organize"])
        try await capture("02 文字输入", in: app, showing: organize)
        organize.tap()

        let save = require(app.buttons["editor.save"])
        try await capture("03 确认清单", in: app, showing: save)
        save.tap()
        for (index, title) in ["报价发给小林", "确认周五的场地", "交第一版设计稿"].enumerated() {
            let task = require(app.buttons["focus.task.\(index)"])
            XCTAssertTrue(task.label.contains(title), task.label)
        }
        let later = require(app.buttons["later.task.0"])
        XCTAssertTrue(later.label.contains("买咖啡豆"))
        assertState(later, "受限")
        let first = app.buttons["focus.task.0"]
        try await capture("04 今日清单", in: app, showing: first)
        first.tap()
        assertState(first, "已完成")
        try await capture("05 已完成 1 项优先事项", in: app, showing: first)

        require(app.buttons["focus.source"]).tap()
        assertSource(app, equals: text)
        try await capture("06 原文", in: app, showing: app.buttons["source.correct"])
        require(app.buttons["source.close"]).tap()
        assertState(first, "已完成")
        openPrintPreview(in: app)
        try await capture("07 打印预览", in: app, showing: app.buttons["print.close"])
        require(app.buttons["print.close"]).tap()

        require(app.buttons["home.history"]).tap()
        let record = historyRow(in: app)
        XCTAssertTrue(record.taskState.contains("1/3"), record.taskState)
        try await capture("08 历史记录", in: app, showing: record)
        require(app.buttons["history.close"]).tap()
        require(app.buttons["home.settings"]).tap()
        let toggle = require(app.switches.matching(identifier: "settings.strict").firstMatch)
        try await capture("09 设置", in: app, showing: toggle)
    }

    private func launchIsolatedApp() throws -> XCUIApplication {
        let app = XCUIApplication()
        let sessionID = UUID().uuidString
        app.launchArguments = ["-DayPageUITest", sessionID]
        app.launch()
        let write = require(app.buttons["home.write"])
        XCTAssertTrue(write.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        let isolated = write.value as? String == "DayPageUITest-\(sessionID)"
        return try XCTUnwrap(isolated ? app : nil, "没有确认独立测试目录，停止操作。")
    }

    private func enter(_ text: String, in app: XCUIApplication) {
        app.buttons["home.write"].tap()
        let entry = require(app.textViews["entry.text"])
        entry.tap()
        entry.typeText(text)
        XCTAssertEqual(entry.value as? String, text)
    }

    private func createPlan(in app: XCUIApplication) {
        enter(original, in: app)
        require(app.buttons["entry.organize"]).tap()
        require(app.buttons["editor.save"]).tap()
        for (index, title) in ["确认合同", "提交设计稿", "核对报价"].enumerated() {
            let item = require(app.buttons["focus.task.\(index)"])
            XCTAssertTrue(item.label.contains(title), item.label)
        }
        XCTAssertTrue(require(app.buttons["later.task.0"]).label.contains("买咖啡豆"))
    }

    private func openPrintPreview(in app: XCUIApplication) {
        require(app.buttons["home.print"]).tap()
        require(app.descendants(matching: .any).matching(identifier: "print.preview").firstMatch)
        require(app.staticTexts["1 页"])
    }

    private func historyRow(in app: XCUIApplication) -> XCUIElement {
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'history.open.'"))
        let onlyRow = require(rows.firstMatch)
        XCTAssertEqual(rows.count, 1)
        return onlyRow
    }

    private func assertSource(_ app: XCUIApplication, equals text: String) {
        let content = NSPredicate(format: "identifier == 'source.text' AND (label == %@ OR value == %@)", text, text)
        require(app.descendants(matching: .any).matching(content).firstMatch)
    }

    private func assertState(_ element: XCUIElement, _ state: String, line: UInt = #line) {
        require(element, line: line)
        XCTAssertTrue(element.wait(for: \.taskState, toEqual: state, timeout: 5),
                      "\(element.identifier) 应为“\(state)”，当前为“\(element.taskState)”", line: line)
    }

    @discardableResult
    private func require(_ element: XCUIElement, line: UInt = #line) -> XCUIElement {
        XCTAssertTrue(element.waitForExistence(timeout: 10), "找不到控件 \(element)", line: line)
        return element
    }

    private func capture(_ name: String, in app: XCUIApplication, showing marker: XCUIElement) async throws {
        XCTAssertTrue(marker.wait(for: \.isHittable, toEqual: true, timeout: 5), name)
        // 原生弹层的按钮可见后，系统仍可能在执行过渡动画。
        try await Task.sleep(for: .milliseconds(600))
        guard app.state == .runningForeground, marker.isHittable else {
            return XCTFail("未停留在预期页面，跳过截图“\(name)”。")
        }
        attach(XCUIScreen.main.screenshot(), name)
    }

    private func attach(_ screenshot: XCUIScreenshot, _ name: String) {
        let attachment = XCTAttachment(screenshot: screenshot, quality: .original)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

private extension XCUIElement {
    var taskState: String { value as? String ?? "" }
}
