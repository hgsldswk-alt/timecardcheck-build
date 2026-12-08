import XCTest

final class FlowUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        executionTimeAllowance = 900
    }

    private func launch(_ arguments: [String] = [], language: String = "en", reset: Bool = true) {
        app?.terminate()
        app = XCUIApplication()
        let locale = language == "en" ? "en_US" : language == "zh-Hans" ? "zh_CN" : "zh_TW"
        app.launchArguments = ["-ui-testing", "-AppleLanguages", "(\(language))", "-AppleLocale", locale] +
            (reset ? ["-reset"] : []) + arguments +
            (arguments.contains("-expired") || arguments.contains("-free") ? [] : ["-pro"])  // 12-08 去试用：原来靠首开 30 天试用跑高级功能
        let setup = #"{"version":1,"alias":"Closing shift","period":7,"rounding":{"interval":15,"start":"up","end":"down"}}"#
        let payload = Data(setup.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        app.launchEnvironment["TC_TEST_CODE"] = "TC1:" + payload + "\n"
        app.launch()
    }

    private func button(_ id: String) -> XCUIElement {
        app.buttons.matching(identifier: id).firstMatch
    }

    private func tap(_ id: String, scroll: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
        let candidate = button(id)
        if !scroll { XCTAssertTrue(candidate.waitForExistence(timeout: 12), id, file: file, line: line) }
        if scroll {
            _ = candidate.waitForExistence(timeout: 2)
            for _ in 0..<7 {
                if app.buttons.matching(identifier: id).allElementsBoundByIndex.contains(where: \.isHittable) { break }
                app.swipeUp()
            }
        }
        let element = app.buttons.matching(identifier: id).allElementsBoundByIndex.first(where: \.isHittable) ?? candidate
        if id == "card.share" {
            let enabled = NSPredicate(format: "enabled == true")
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: enabled, object: element)], timeout: 10), .completed)
        }
        XCTAssertTrue(element.exists && element.isHittable, id, file: file, line: line)
        element.tap()
    }

    private func replaceEntry(_ value: String) {
        let field = app.textFields["entry.input"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        let current = (field.value as? String) ?? ""
        if current != field.placeholderValue {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count + 2))
        }
        field.typeText(value)
        tap("entry.done")
    }

    func testFreshPunchBreakClockOutUndoAndRelaunch() {
        launch()
        XCTAssertEqual(app.alerts.count, 0)
        tap("clock.in")
        XCTAssertTrue(button("clock.out").waitForExistence(timeout: 8))
        tap("break.start")
        XCTAssertTrue(button("break.end").waitForExistence(timeout: 8))
        tap("clock.out")
        XCTAssertTrue(button("clock.lastShift").waitForExistence(timeout: 8))
        tap("clock.undo")
        XCTAssertTrue(button("break.end").waitForExistence(timeout: 8))
        launch(reset: false)
        XCTAssertTrue(button("break.end").waitForExistence(timeout: 8))
        tap("break.end")
        tap("clock.out")
        XCTAssertTrue(button("clock.in").waitForExistence(timeout: 8))
    }

    func testSaveFailureKeepsStateAndRetry() {
        launch(["-fail-punch"])
        tap("clock.in")
        XCTAssertTrue(app.buttons["message.dismiss"].waitForExistence(timeout: 8))
        XCTAssertTrue(button("clock.in").exists)
        tap("message.dismiss")
        tap("clock.in")
        XCTAssertTrue(button("clock.out").waitForExistence(timeout: 8))
    }

    func testTwoTapEmployerEntryAndTotalStaySeparate() {
        launch(["-fixture"])
        tap("tab.reconcile")
        tap("mode.shift")  // 12-08：样例数据是逐班；新用户默认总工时见 LedgerTests.testEmployerEntryDefaultsToPeriodTotal
        tap("entry.shift.0")
        replaceEntry("7:55")
        XCTAssertTrue(button("entry.shift.0").waitForExistence(timeout: 8))
        tap("mode.total")
        replaceEntry("31.5")
        XCTAssertTrue(button("entry.total").waitForExistence(timeout: 8))
        tap("mode.shift")
        XCTAssertTrue(button("entry.shift.0").waitForExistence(timeout: 8))
        XCTAssertEqual(button("entry.shift.0").value as? String, "7:55")
    }

    func testReportAndAnonymousImageGenerateWithoutSystemShare() {
        launch(["-fixture"])
        tap("tab.reconcile")
        tap("reconcile.export", scroll: true)
        tap("export.pdf", scroll: true)
        XCTAssertTrue(app.staticTexts["share.requested"].waitForExistence(timeout: 8))
        tap("export.csv", scroll: true)
        XCTAssertTrue(app.staticTexts["share.requested"].waitForExistence(timeout: 8))
        if !button("export.close").isHittable { app.swipeDown() }
        tap("export.close")
        tap("reconcile.share", scroll: true)
        tap("card.share", scroll: true)
        XCTAssertTrue(app.staticTexts["share.requested"].waitForExistence(timeout: 8))
    }

    func testCodeImportAndManualShift() {
        launch()
        tap("today.settings")
        tap("settings.paste")
        tap("code.import")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == %@", "Closing shift")).firstMatch.waitForExistence(timeout: 6))
        tap("settings.back")
        tap("tab.week")
        tap("week.add")
        tap("shiftEditor.save")
        XCTAssertTrue(button("week.shift.0").waitForExistence(timeout: 8))
        tap("week.shift.0")
        tap("shift.edit")
        tap("shiftEditor.save")
        XCTAssertTrue(button("shift.edit").waitForExistence(timeout: 8))
    }

    func testFreeShiftComparisonOpensPaywall() {
        launch(["-fixture", "-free"])
        tap("tab.reconcile")
        tap("mode.shift")
        XCTAssertTrue(button("paywall.restore").waitForExistence(timeout: 8))
    }

    func testFreeCanShareResultCard() {
        launch(["-fixture", "-free"])
        tap("tab.reconcile")
        tap("reconcile.share", scroll: true)
        tap("card.share", scroll: true)
        XCTAssertTrue(app.staticTexts["share.requested"].waitForExistence(timeout: 8))
        XCTAssertFalse(button("paywall.restore").exists)
    }

    func testExpiredKeepsCoreAndSavedProof() {
        launch(["-fixture", "-expired"])
        tap("tab.week")
        tap("week.shift.2", scroll: true)
        XCTAssertTrue(button("shift.attachment.0").waitForExistence(timeout: 8))
        tap("shift.rounding", scroll: true)
        XCTAssertTrue(button("paywall.restore").waitForExistence(timeout: 8))
        tap("editor.close")
        tap("shift.back")
        tap("tab.today")
        tap("clock.in")
        XCTAssertTrue(button("clock.out").waitForExistence(timeout: 8))
    }

    func testShiftNotePersistsAfterLeavingAndRelaunching() {
        launch(["-fixture"])
        tap("tab.week")
        tap("week.shift.0")

        let value = "Asked about the break deduction"
        let field = app.descendants(matching: .any).matching(identifier: "shift.note").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText(value)
        tap("shift.edit")
        tap("editor.close")
        tap("shift.back")
        tap("week.shift.0")
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        XCTAssertEqual(field.value as? String, value)

        launch(["-fixture"], reset: false)
        tap("tab.week")
        tap("week.shift.0")
        let restored = app.descendants(matching: .any).matching(identifier: "shift.note").firstMatch
        XCTAssertTrue(restored.waitForExistence(timeout: 8))
        XCTAssertEqual(restored.value as? String, value)
    }

    func testPrimaryPunchAccessibilityAtLargeTextSize() {
        launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        let clock = button("clock.in")
        XCTAssertTrue(clock.waitForExistence(timeout: 8))
        XCTAssertGreaterThanOrEqual(clock.frame.height, 44)
        XCTAssertEqual(clock.label, "Clock in")
        tap("clock.in", scroll: true)
        XCTAssertTrue(button("clock.out").waitForExistence(timeout: 8))
    }

    func testStoreScreenshots() throws {
        for language in ["en", "zh-Hans", "zh-Hant"] {
            launch(["-fixture"], language: language)
            XCTAssertTrue(button("clock.in").waitForExistence(timeout: 12))
            XCTAssertEqual(button("clock.in").label, language == "en" ? "Clock in" : "上班打卡")
            try shot("store-\(language)-01-home")
            tap("tab.week")
            XCTAssertTrue(button("week.shift.2").waitForExistence(timeout: 8))
            try shot("store-\(language)-02-week")
            tap("tab.reconcile")
            XCTAssertTrue(button("entry.detail.2").waitForExistence(timeout: 8))
            try shot("store-\(language)-03-reconcile")
            tap("entry.detail.2")
            XCTAssertTrue(button("shift.attachment.0").waitForExistence(timeout: 8))
            try shot("store-\(language)-04-proof")
            tap("shift.rounding", scroll: true)
            XCTAssertTrue(button("round.edit").waitForExistence(timeout: 8))
            try shot("store-\(language)-05-rounding")
        }
        launch(["-fixture", "-paywall", "-free"], language: "zh-Hans")  // paywall shot needs the buy button (not Pro)
        XCTAssertTrue(button("paywall.buy").waitForExistence(timeout: 8))
        try shot("paid-01-paywall")
    }

    private func shot(_ name: String) throws {
        let screenshot = XCUIScreen.main.screenshot()
        let item = XCTAttachment(screenshot: screenshot)
        item.name = name
        item.lifetime = .keepAlways
        add(item)
        if let path = ProcessInfo.processInfo.environment["SHOTS_DIR"] ?? ProcessInfo.processInfo.environment["TEST_RUNNER_SHOTS_DIR"] {
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? screenshot.pngRepresentation.write(to: directory.appendingPathComponent(name + ".png"))
        }
    }
}
