import XCTest

// Opt-in scheme. Use an isolated simulator.
final class LocalAnalysisUITests: XCTestCase {
#if TIMEWEAVE_AGENT_INTEGRATION
    @MainActor
    func testMobileAgentRoundTrip() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["--reset-ledger-for-ui-testing", "--test-agent-loop", "-AppleLocale", "zh_CN"]
        app.launch()
        let editor = app.textFields["assistantComposer"]
        XCTAssertTrue(editor.waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["想让我做什么？"].waitForExistence(timeout: 3))
        XCTAssertLessThan(editor.frame.midY, app.frame.height / 2)
        let picker = app.buttons["assistantModelPicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 8))
        XCTAssertEqual(picker.value as? String, "Qwen3.7 Plus")
        capture(app, "首页")
        picker.tap()
        let maxChoice = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Qwen4 Max")).firstMatch
        XCTAssertTrue(maxChoice.waitForExistence(timeout: 4))
        capture(app, "选择模型")
        maxChoice.tap()
        XCTAssertEqual(picker.value as? String, "Qwen4 Max")
        let originalY = editor.frame.minY
        editor.tap()
        editor.typeText("看看手机电量，然后帮我倒计时五分钟")
        XCTAssertLessThan(editor.frame.minY, originalY)
        capture(app, "输入")
        app.buttons["assistantSend"].tap()
        let reject = app.buttons["assistantActionDismiss"]
        XCTAssertTrue(reject.waitForExistence(timeout: 20), app.debugDescription)
        capture(app, "执行中")
        XCTAssertEqual(picker.value as? String, "Qwen4 Max")
        picker.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Qwen3.8 Flash")).firstMatch.tap()
        XCTAssertEqual(picker.value as? String, "Qwen3.8 Flash")
        reject.tap()
        XCTAssertTrue(app.staticTexts["已读取手机状态，未启动倒计时。"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["deviceOutcomeSummary"].exists)
        capture(app, "回执")
        XCTAssertEqual(picker.value as? String, "Qwen3.8 Flash")
        editor.tap()
        editor.typeText("接着说")
        app.buttons["assistantSend"].tap()
        XCTAssertTrue(app.staticTexts["刚才的倒计时已取消。"].waitForExistence(timeout: 15))
        app.buttons["assistantBack"].tap()
        XCTAssertEqual(picker.value as? String, "Qwen3.7 Plus")
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("帮我分析一下，淘宝、拼多多、京东的iPhone duo，哪个更便宜，该如何选择")
        capture(app, "原话")
        app.buttons["assistantSend"].tap()
        XCTAssertTrue(app.buttons["deviceStartShopping"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.staticTexts["iPhone duo"].exists)
        capture(app, "首次启用")
        app.buttons["跳过本次查价"].tap()
        XCTAssertTrue(app.staticTexts["没有查询价格。"].waitForExistence(timeout: 15))
        app.buttons["assistantBack"].tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        picker.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Qwen3.8 Flash")).firstMatch.tap()
        editor.tap()
        editor.typeText("帮我比价农夫山泉 550ml 24瓶")
        app.buttons["assistantSend"].tap()
        let screenshots = app.buttons["testShoppingScreens"]
        XCTAssertTrue(screenshots.waitForExistence(timeout: 15), app.debugDescription)
        screenshots.tap()
        let consent = app.buttons["confirmShoppingUpload"]
        XCTAssertTrue(consent.waitForExistence(timeout: 5))
        XCTAssertTrue(consent.label.contains("Qwen3.8 Flash"))
        XCTAssertFalse(app.staticTexts["shoppingReceiptSummary"].waitForExistence(timeout: 1))
        capture(app, "三张截图待确认")
        if !consent.isHittable { app.swipeUp() }
        consent.tap()
        XCTAssertTrue(app.staticTexts["只有一家有效报价，不能判断哪家更便宜。"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(app.staticTexts["shoppingReceiptSummary"].label, "仅1/3 家有报价，暂不能比较")
        capture(app, "单家报价")
        app.buttons["assistantBack"].tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("最近七天的时间都去哪了")
        app.buttons["assistantSend"].tap()
        let approve = app.buttons["deviceToolApprove"]
        XCTAssertTrue(approve.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.staticTexts["deviceTimePreview"].exists)
        capture(app, "汇总预览")
        approve.tap()
        XCTAssertTrue(app.staticTexts["测试账本没有已完成的记录。"].waitForExistence(timeout: 25))
        app.buttons["assistantBack"].tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("帮我核对页面上的步行时间")
        app.buttons["assistantSend"].tap()
        XCTAssertTrue(approve.waitForExistence(timeout: 15), app.debugDescription)
        approve.tap()
        let vision = app.buttons["pageReviewVision"]
        XCTAssertTrue(vision.waitForExistence(timeout: 6), app.debugDescription)
        vision.tap()
        let prompt = app.alerts.firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 5))
        prompt.buttons["取消"].tap()
        vision.tap()
        prompt.buttons["仅本次发送"].tap()
        let text = app.textViews["pageReviewText"]
        let reviewed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "15 分钟"), object: text)
        XCTAssertEqual(XCTWaiter.wait(for: [reviewed], timeout: 12), .completed, app.debugDescription)
        app.swipeUp()
        let confirmed = app.switches["pageGoalConfirmed"]
        XCTAssertTrue(confirmed.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(confirmed.value as? String, "0")
        capture(app, "页面核对")
        confirmed.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.5)).tap()
        app.buttons["pageConfirmText"].tap()
        XCTAssertTrue(app.staticTexts["页面显示预计步行 15 分钟。"].waitForExistence(timeout: 15), app.debugDescription)
        capture(app, "页面回执")
        app.buttons["assistantBack"].tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        capture(app, "最近会话")
    }
#endif

    @MainActor
    func testPriceCommandOffersLocalSearchBeforeFirstShortcutRun() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["--reset-ledger-for-ui-testing", "-shopping.shortcut.confirmed", "NO"]
        app.launch()
        let editor = app.textFields["assistantComposer"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.tap()
        editor.typeText("帮我比价 农夫山泉 550ml 24瓶")
        app.buttons["assistantSend"].tap()
        let product = app.textFields["comparisonProduct"]
        XCTAssertTrue(product.waitForExistence(timeout: 6))
        XCTAssertEqual(product.value as? String, "农夫山泉 550ml 24瓶")
        XCTAssertTrue(app.buttons["compareThreeStores"].isEnabled)
        XCTAssertTrue(app.textFields["price_淘宝"].exists)
        capture(app, "三家比价首次使用")
    }

    @MainActor
    func testAssistantOfflineProposalAndRecords() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["--reset-ledger-for-ui-testing", "-AppleLocale", "zh_CN"]
        app.launch()
        let editor = app.textFields["assistantComposer"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        capture(app, "个人助手首页")
        editor.tap()
        editor.typeText("导航到北京南站")
        app.buttons["assistantSend"].tap()
        let close = app.buttons["assistantActionDismiss"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["北京南站"].exists)
        capture(app, "本机导航预览")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 3))
        app.buttons["quick_calendar"].tap()
        XCTAssertTrue(app.textFields["assistantActionTitle"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["assistantActionConfirm"].isEnabled)
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 3))
        app.tabBars.buttons["记录"].tap()
        XCTAssertTrue(app.buttons["startTimer"].waitForExistence(timeout: 5))
        app.buttons["startTimer"].tap()
        app.tabBars.buttons["助手"].tap()
        XCTAssertTrue(app.staticTexts["正在计时"].waitForExistence(timeout: 5))
        app.tabBars.buttons["记录"].tap()
        XCTAssertTrue(app.buttons["stopTimer"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testAssistantCompareAndPermissions() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments.append("--reset-ledger-for-ui-testing")
        app.launch()
        let compare = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "商品比价")).firstMatch
        XCTAssertTrue(compare.waitForExistence(timeout: 5))
        compare.tap()
        let a = app.textFields["price_淘宝"]
        XCTAssertTrue(a.waitForExistence(timeout: 3))
        a.tap()
        a.typeText("1450")
        let b = app.textFields["price_京东"]
        b.tap()
        b.typeText("1299")
        XCTAssertTrue(app.staticTexts["最低"].waitForExistence(timeout: 4))
        capture(app, "比价核对")
        if !app.buttons["生成比价分析草稿"].isHittable { app.swipeUp() }
        app.buttons["生成比价分析草稿"].tap()
        let editor = app.textFields["assistantComposer"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue((editor.value as? String)?.contains("1299") == true)
        app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "查看安排")).firstMatch.tap()
        XCTAssertTrue(app.buttons["assistantAgendaRead"].waitForExistence(timeout: 4))
    }

    @MainActor
    private func openRecordedDay() -> XCUIApplication {
        let app = openTimerEditor()
        selectWorkCategory(in: app)
        let note = app.textFields["entryNote"]
        note.tap()
        note.typeText("阅读高效能与 Swift")
        app.buttons["finishEntryNote"].tap()
        app.buttons["saveEntry"].tap()
        XCTAssertTrue(app.buttons["timeEntry"].waitForExistence(timeout: 5))
        return app
    }

    @MainActor
    private func capture(_ app: XCUIApplication, _ name: String) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    @MainActor
    func testCalendarAndNoteSearchOpenOriginalEntry() {
        let app = openRecordedDay()
        app.buttons["recordCalendar"].tap()
        let today = app.buttons["calendarDay\(Calendar.current.component(.day, from: Date()))"]
        XCTAssertTrue(today.waitForExistence(timeout: 5))
        XCTAssertEqual(today.value as? String, "有记录")
        capture(app, "日期标记")
        today.tap()
        XCTAssertTrue(today.waitForNonExistence(timeout: 5))
        app.buttons["searchRecords"].tap()
        let search = app.textFields["recordNoteSearch"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("高效能\n")
        let result = app.buttons["recordResult"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        capture(app, "备注搜索")
        let filter = app.buttons["recordCategoryFilter"]
        filter.tap()
        app.buttons["阅读"].tap()
        XCTAssertTrue(result.waitForNonExistence(timeout: 5))
        filter.tap()
        app.buttons["工作"].tap()
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("xyz")
        XCTAssertTrue(result.waitForNonExistence(timeout: 5))
        app.buttons["清除关键词"].tap()
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        result.tap()
        XCTAssertTrue(app.textFields["entryNote"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["entryNote"].value as? String, "阅读高效能与 Swift")
        app.buttons["分类，阅读"].tap()
        app.buttons["saveEntry"].tap()
        XCTAssertTrue(app.buttons["saveEntry"].waitForNonExistence(timeout: 5))
        app.tabBars.buttons["分类"].tap()
        XCTAssertEqual(app.buttons["编辑分类，阅读"].value as? String, "1 条记录")
    }

    @MainActor
    func testStatisticsPeriodsAndDrillDown() {
        let app = openRecordedDay()
        app.tabBars.buttons["统计"].tap()
        let range = app.segmentedControls["recordPeriod"]
        XCTAssertTrue(range.waitForExistence(timeout: 5))
        for title in ["年", "月", "周", "天"] {
            range.buttons[title].tap()
            XCTAssertTrue(app.buttons["statisticsCategory_工作"].exists)
        }
        app.buttons["上一期"].tap()
        XCTAssertTrue(app.buttons["statisticsCategory_工作"].waitForNonExistence(timeout: 5))
        app.buttons["回到当前周期"].tap()
        range.buttons["自定义"].tap()
        app.buttons["applyRecordRange"].tap()
        XCTAssertTrue(app.buttons["changeCustomRange"].waitForExistence(timeout: 5))
        capture(app, "自定义统计")
        let slice = app.buttons["statisticsSlice_工作"]
        slice.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).tap()
        XCTAssertTrue(slice.isSelected)
        app.buttons["statisticsAllRecords"].tap()
        XCTAssertTrue(app.buttons["recordResult"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["changeCustomRange"].exists)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["statisticsCategory_工作"].tap()
        XCTAssertTrue(app.buttons["recordResult"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["工作"].exists)
    }

    @MainActor
    func testDeletePromptShowsAssociatedRecordsAndResetsFilters() {
        let app = openRecordedDay()
        app.tabBars.buttons["分类"].tap()
        app.buttons["删除分类，工作"].tap()
        app.buttons["查看关联记录"].tap()
        let record = app.buttons["recordResult"]
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        capture(app, "分类详情")
        app.segmentedControls["recordPeriod"].buttons["年"].tap()
        app.buttons["上一期"].tap()
        XCTAssertTrue(record.waitForNonExistence(timeout: 5))
        app.buttons["删除分类"].tap()
        XCTAssertFalse(app.buttons["确认删除"].exists)
        app.buttons["查看关联记录"].tap()
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        record.tap()
        app.buttons["deleteEntry"].tap()
        app.buttons["删除记录"].tap()
        XCTAssertTrue(record.waitForNonExistence(timeout: 5))
        app.buttons["删除分类"].tap()
        app.buttons["确认删除"].tap()
        XCTAssertTrue(app.buttons["categoryRecords-阅读"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["categoryRecords-工作"].exists)
    }

    @MainActor
    func testAssistantShowsRangeWithoutRecurringDisclosure() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments.append("--reset-ledger-for-ui-testing")
        app.launch()
        app.tabBars.buttons["统计"].tap()

        for period in ["今天", "近 7 天", "近 30 天"] {
            let link = app.buttons["AI 分析\(period)"]
            XCTAssertTrue(link.waitForExistence(timeout: 5))
            if !link.isHittable { app.swipeUp() }
            link.tap()
            let selected = app.buttons["analysisPeriod"]
            XCTAssertTrue(selected.waitForExistence(timeout: 5))
            XCTAssertEqual(selected.label, period)
            XCTAssertFalse(app.staticTexts["analysisDisclosure"].exists)
            XCTAssertFalse(app.buttons["sendAnalysisMessage"].isEnabled)
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
    }

    @MainActor
    func testPluginsExplainAccountRequirement() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments.append("--reset-ledger-for-ui-testing")
        app.launch()
        app.tabBars.buttons["统计"].tap()
        app.buttons["statisticsPlugins"].tap()
        XCTAssertTrue(app.navigationBars["插件"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["账号与同步"].exists)
        capture(app, "每日复盘插件")
    }

    @MainActor
    func testOnlyRemoteServiceIsOffered() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments.append("--reset-ledger-for-ui-testing")
        app.launch()
        app.tabBars.buttons["统计"].tap()
        app.buttons["AI 分析近 7 天"].tap()
        XCTAssertTrue(app.buttons["analysisConversations"].waitForExistence(timeout: 5))
        app.buttons["analysisConversations"].tap()
        XCTAssertTrue(app.buttons["sidebarPlugins"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["复盘历史"].exists)
        capture(app, "助手侧边栏")
        app.buttons["analysisServiceSettings"].tap()
        XCTAssertTrue(app.textFields["remoteServiceAddress"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["scanRemotePairingCode"].exists)
        XCTAssertFalse(app.buttons["本地"].exists)
        XCTAssertFalse(app.textFields["localServiceAddress"].exists)
    }

    @MainActor
    func testAccountFormAndRegistrationEntry() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments.append("--reset-ledger-for-ui-testing")
        app.launch()
        app.tabBars.buttons["账号"].tap()
        let submit = app.buttons["submitAccount"]
        XCTAssertTrue(submit.waitForExistence(timeout: 5))
        XCTAssertFalse(submit.isEnabled)
        XCTAssertTrue(app.textFields["accountUsername"].exists)
        XCTAssertTrue(app.secureTextFields["accountPassword"].exists)
        app.buttons["注册"].tap()
        XCTAssertEqual(submit.label, "注册并登录")
        app.buttons["服务设置与扫码配对"].tap()
        XCTAssertTrue(app.buttons["scanRemotePairingCode"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["localServiceAddress"].exists)
    }

    @MainActor
    func testDraggingStartMinutesLeavesEndTimeUnchanged() throws {
        let app = openTimerEditor()
        let start = app.datePickers["startTimePicker"].pickerWheels
        let end = app.datePickers["endTimePicker"].pickerWheels
        let minutes = start.element(boundBy: 1)
        let originalMinutes = try XCTUnwrap(minutes.value as? String).prefix(while: \.isNumber)
        // At :00 both adjacent minute values are in the future for the current hour.
        if originalMinutes == "00" { try setStartTimeAtLeastOneMinuteEarlier(in: app) }
        let originalEnd = end.allElementsBoundByIndex.map { $0.value as? String }
        XCTAssertEqual(originalEnd.count, 2)

        // A coordinate drag exercises hit testing, which adjust(toPickerWheelValue:) bypasses.
        let finger = minutes.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.5))
        finger.press(
            forDuration: 0.1, thenDragTo: finger.withOffset(CGVector(dx: 0, dy: 40)),
            withVelocity: .slow, thenHoldForDuration: 0.2
        )

        XCTAssertEqual(end.allElementsBoundByIndex.map { $0.value as? String }, originalEnd)
        let updatedMinutes = try XCTUnwrap(minutes.value as? String).prefix(while: \.isNumber)
        XCTAssertNotEqual(updatedMinutes, originalMinutes)
    }

    @MainActor
    func testEntryNoteStaysAboveKeyboardAndCanFinishEditing() throws {
        let app = openTimerEditor()
        selectWorkCategory(in: app)
        let note = app.textFields["entryNote"]
        let close = app.buttons["closeEntryEditor"]
        let originalY = note.frame.minY
        note.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        let text = "整理会议记录\n确认下周计划"
        note.typeText(text)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "EntryEditor 两行备注与键盘"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let save = app.buttons["saveEntry"]
        XCTAssertLessThan(note.frame.minY, originalY)
        XCTAssertGreaterThanOrEqual(note.frame.minY, close.frame.maxY)
        XCTAssertLessThanOrEqual(note.frame.maxY, save.frame.minY)
        XCTAssertLessThanOrEqual(save.frame.maxY, keyboard.frame.minY)
        XCTAssertTrue(note.isHittable)
        let done = app.buttons["finishEntryNote"]
        XCTAssertTrue(done.isHittable)
        done.tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        XCTAssertEqual(note.value as? String, text)
        save.tap()
        let entry = app.buttons["timeEntry"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        XCTAssertEqual(note.value as? String, text)
    }

    @MainActor
    private func openTimerEditor() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["--reset-ledger-for-ui-testing", "-AppleLocale", "zh_CN"]
        app.launch()
        app.tabBars.buttons["记录"].tap()
        app.buttons["startTimer"].tap()
        app.buttons["stopTimer"].tap()
        XCTAssertTrue(app.buttons["saveEntry"].waitForExistence(timeout: 5))
        return app
    }

    @MainActor
    func testDeleteUnusedCategoriesAndKeepLastCategory() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments.append("--reset-ledger-for-ui-testing")
        app.launch()
        app.tabBars.buttons["分类"].tap()

        for name in ["阅读", "睡觉", "其他"] {
            let remove = app.buttons["删除分类，\(name)"]
            XCTAssertTrue(remove.waitForExistence(timeout: 5))
            remove.tap()
            app.buttons["确认删除"].tap()
            XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
        }
        let last = app.buttons["删除分类，工作"]
        XCTAssertTrue(last.exists)
        XCTAssertFalse(last.isEnabled)
    }

    @MainActor
    func testDeleteUsedCategoryFromEditorMigratesRecord() {
        let app = openTimerEditor()
        selectWorkCategory(in: app)
        app.buttons["saveEntry"].tap()
        XCTAssertTrue(app.buttons["timeEntry"].waitForExistence(timeout: 5))
        app.tabBars.buttons["分类"].tap()
        app.buttons["编辑分类，工作"].tap()
        app.buttons["删除分类"].tap()
        XCTAssertFalse(app.buttons["确认删除"].exists)
        app.buttons["迁移到「阅读」并删除原分类"].tap()
        XCTAssertTrue(app.textFields["categoryName"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["编辑分类，工作"].exists)
        XCTAssertEqual(app.buttons["编辑分类，阅读"].value as? String, "1 条记录")
    }

    @MainActor
    func testTimerStartStopOpensConfirmationAndSaves() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments.append("--reset-ledger-for-ui-testing")
        app.launch()
        app.tabBars.buttons["记录"].tap()

        XCTAssertTrue(app.buttons["startTimer"].waitForExistence(timeout: 5))
        let initialEntryCount = app.buttons.matching(identifier: "timeEntry").count
        app.buttons["startTimer"].tap()
        XCTAssertTrue(app.buttons["stopTimer"].waitForExistence(timeout: 5))
        app.buttons["stopTimer"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["entryEditorOverlay"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(app.sheets.count, 0)
        XCTAssertTrue(app.buttons["saveEntry"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["分类，工作"].isHittable)
        XCTAssertTrue(app.textFields["entryNote"].isHittable)
        assertEditorContentIsFullyVisible(in: app)
        let singleScreenLayout = XCTAttachment(screenshot: app.screenshot())
        singleScreenLayout.name = "EntryEditor 单屏布局"
        singleScreenLayout.lifetime = .keepAlways
        add(singleScreenLayout)
        selectWorkCategory(in: app)
        app.buttons["saveEntry"].tap()

        XCTAssertTrue(app.buttons["startTimer"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "timeEntry").count, initialEntryCount + 1)
        XCTAssertTrue(app.staticTexts["工作"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testManyCategoriesKeepEditorOnOneScreen() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["--reset-ledger-for-ui-testing", "--seed-many-categories-for-ui-testing"]
        app.launch()
        app.tabBars.buttons["记录"].tap()

        XCTAssertTrue(app.buttons["startTimer"].waitForExistence(timeout: 5))
        app.buttons["startTimer"].tap()
        XCTAssertTrue(app.buttons["stopTimer"].waitForExistence(timeout: 5))
        app.buttons["stopTimer"].tap()

        XCTAssertTrue(app.buttons["更多分类"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["更多分类"].isHittable)
        XCTAssertTrue(app.textFields["entryNote"].isHittable)
        XCTAssertTrue(app.buttons["saveEntry"].isHittable)
        assertEditorContentIsFullyVisible(in: app)
    }
    @MainActor
    func testUnavailableServerShowsRetry() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--reset-ledger-for-ui-testing")
        app.launch()
        app.tabBars.buttons["统计"].tap()
        app.buttons["AI 分析近 7 天"].tap()
        XCTAssertTrue(app.scrollViews["analysisTimeline"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["暂时无法分析"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["重试"].exists)
    }
    @MainActor
    func testSnapshotAnalysisReachesServerAndDisplaysAnswer() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments.append("--reset-ledger-for-ui-testing")
        app.launch()
        app.tabBars.buttons["统计"].tap()
        app.buttons["AI 分析近 7 天"].tap()
        XCTAssertTrue(app.scrollViews["analysisTimeline"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["analysisComposer"].exists)
        XCTAssertTrue(app.buttons["sendAnalysisMessage"].exists)
        XCTAssertTrue(app.buttons["newAnalysisConversation"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["sendAnalysisMessage"].isEnabled)
        app.buttons["quickAnalysis"].tap()
        app.buttons["sendAnalysisMessage"].tap()
        XCTAssertTrue(app.otherElements["assistantMessage"].waitForExistence(timeout: 40), app.debugDescription)
        XCTAssertFalse(app.staticTexts["暂时无法分析"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.lifetime = .keepAlways
        add(screenshot)

        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.tabBars.buttons["记录"].tap()
        let initialEntryCount = app.buttons.matching(identifier: "timeEntry").count
        app.buttons["startTimer"].tap()
        XCTAssertTrue(app.buttons["stopTimer"].waitForExistence(timeout: 5))
        app.buttons["stopTimer"].tap()
        XCTAssertTrue(app.buttons["saveEntry"].waitForExistence(timeout: 5))
        try setStartTimeAtLeastOneMinuteEarlier(in: app)
        selectWorkCategory(in: app)
        app.buttons["saveEntry"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["entryEditorOverlay"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "timeEntry").count, initialEntryCount + 1)
        let savedDuration = app.staticTexts["entryDuration"]
        XCTAssertTrue(savedDuration.waitForExistence(timeout: 5))
        XCTAssertNotEqual(savedDuration.label, "不足 1 分钟")
        app.tabBars.buttons["统计"].tap()
        app.buttons["AI 分析近 7 天"].tap()
        app.buttons["newAnalysisConversation"].tap()
        XCTAssertTrue(app.buttons["quickAnalysis"].waitForExistence(timeout: 5))
        app.buttons["quickAnalysis"].tap()
        app.buttons["sendAnalysisMessage"].tap()
        XCTAssertFalse(app.alerts.buttons["确认发送"].exists)
        XCTAssertTrue(app.otherElements["assistantMessage"].waitForExistence(timeout: 40), app.debugDescription)
        let recorded = XCTAttachment(screenshot: app.screenshot())
        recorded.lifetime = .keepAlways
        add(recorded)
    }

    @MainActor
    private func selectWorkCategory(in app: XCUIApplication) {
        let work = app.buttons["分类，工作"]
        XCTAssertTrue(work.waitForExistence(timeout: 5))
        work.tap()
    }

    @MainActor
    private func assertEditorContentIsFullyVisible(
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let overlay = app.descendants(matching: .any)["entryEditorOverlay"]
        let category = app.buttons["分类，工作"]
        let note = app.textFields["entryNote"]
        let save = app.buttons["saveEntry"]

        XCTAssertTrue(overlay.frame.contains(category.frame), "分类被面板裁切：\(category.frame)", file: file, line: line)
        XCTAssertTrue(overlay.frame.contains(note.frame), "备注被面板裁切：\(note.frame)", file: file, line: line)
        XCTAssertTrue(overlay.frame.contains(save.frame), "确定按钮被面板裁切：\(save.frame)", file: file, line: line)
        XCTAssertLessThanOrEqual(category.frame.maxY, note.frame.minY, "分类与备注发生遮挡", file: file, line: line)
        XCTAssertLessThanOrEqual(note.frame.maxY, save.frame.minY, "备注与确定按钮发生遮挡", file: file, line: line)
    }

    @MainActor
    private func setStartTimeAtLeastOneMinuteEarlier(in app: XCUIApplication) throws {
        let wheels = app.datePickers["startTimePicker"].pickerWheels
        let hourWheel = wheels.element(boundBy: 0)
        XCTAssertTrue(hourWheel.waitForExistence(timeout: 5))
        let components = Calendar.current.dateComponents([.hour, .minute], from: Date())
        let hour = components.hour ?? 0
        let minute = components.minute ?? 0
        if hour > 0 {
            hourWheel.adjust(toPickerWheelValue: String(hour - 1))
            let minuteWheel = wheels.element(boundBy: 1)
            XCTAssertTrue(minuteWheel.exists)
            minuteWheel.adjust(toPickerWheelValue: "00")
        } else if minute > 0 {
            let minuteWheel = wheels.element(boundBy: 1)
            XCTAssertTrue(minuteWheel.exists)
            minuteWheel.adjust(toPickerWheelValue: "00")
        } else {
            throw XCTSkip("午夜第 1 分钟内无法只靠同日时间滚轮构造已发生的一分钟记录。")
        }
    }
}
