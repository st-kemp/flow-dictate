import XCTest

/// Simulator beta test: screenshots of the app, a dictation attempt, the Flow keyboard,
/// and the in-app speech self-test. Run by .github/workflows/simulator-test.yml.
/// Screenshots go to $SCREENSHOT_DIR (TEST_RUNNER_SCREENSHOT_DIR) and to the result bundle.
final class FlowDictateUITests: XCTestCase {
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private let env = ProcessInfo.processInfo.environment

    override func setUp() {
        continueAfterFailure = true
    }

    // MARK: - Tests (run in name order)

    func test1_SpeechSelfTest() {
        let app = XCUIApplication()
        app.launchEnvironment["FD_SELFTEST"] = "1"
        if let clips = env["CLIPS_DIR"] { app.launchEnvironment["FD_SELFTEST_DIR"] = clips }
        if let out = env["RESULTS_PATH"] { app.launchEnvironment["FD_SELFTEST_OUT"] = out }
        app.launch()

        let status = app.staticTexts["selftest-status"]
        let deadline = Date().addingTimeInterval(900)
        var sawPrompt = false
        while Date() < deadline {
            if acceptSystemAlert() { sawPrompt = true; snap("04-speech-permission-accepted") }
            if status.exists, status.label.hasPrefix("SELFTEST DONE") { break }
            sleep(2)
        }
        snap("05-selftest-done")
        note("Speech prompt seen: \(sawPrompt). Final status: \(status.exists ? status.label : "missing")")
        XCTAssertTrue(status.exists && status.label.hasPrefix("SELFTEST DONE"), "Self-test did not finish")
    }

    func test2_MainScreenAndDictation() {
        let app = XCUIApplication()
        app.launch()
        sleep(2)
        snap("10-main-screen")
        app.swipeUp()
        sleep(1)
        snap("11-main-screen-scrolled")
        app.swipeDown()

        let dictate = app.buttons["Dictate"]
        if dictate.waitForExistence(timeout: 5) { dictate.tap() }
        for _ in 0..<3 { if acceptSystemAlert(timeout: 3) { sleep(1) } }
        sleep(4)
        snap("12-dictating")
        let stop = app.buttons["Stop"]
        if stop.exists {
            stop.tap()
            sleep(5)
        }
        snap("13-after-stop")
    }

    /// The Diagnostics screen renders and lists the App Group lines.
    func test2b_Diagnostics() {
        let app = XCUIApplication()
        app.launch()
        let link = app.buttons["settingsLink"].exists ? app.buttons["settingsLink"] : app.descendants(matching: .any)["settingsLink"]
        for _ in 0..<4 where !link.isHittable { app.swipeUp() }
        if link.waitForExistence(timeout: 5) { link.tap() }
        sleep(1)
        snap("15-settings")
        let diagnostics = app.descendants(matching: .any)["diagnosticsLink"]
        for _ in 0..<4 where !diagnostics.isHittable { app.swipeUp() }
        if diagnostics.waitForExistence(timeout: 5) { diagnostics.tap() }
        sleep(2)
        snap("16-diagnostics")
        note("Diagnostics screen shown: \(app.descendants(matching: .any)["diagnosticsView"].exists)")
    }

    func test3_FlowKeyboard() {
        // A. Add the keyboard (Full Access off) and look for it.
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        let path = openKeyboardSettings(settings)
        snap("20-settings-keyboards")
        var added = false
        if tap(settings, "Add New Keyboard") {
            snap("21-add-new-keyboard")
            added = tap(settings, "Flow")
            sleep(2)
            snap("22-after-adding-flow")
        }
        note("Settings path: \(path); Flow added: \(added)")

        let app = XCUIApplication()
        let shownOff = showFlowKeyboard(app, tag: "a-fullaccess-off")
        note("Full Access OFF: Flow keyboard visible: \(shownOff)")
        if shownOff {
            // "Insert last" lives in the keyboard's menu panel (the Menu button at the top left).
            app.buttons["Menu"].tap()
            let insert = app.buttons["Insert last"]
            if insert.waitForExistence(timeout: 3) { insert.tap() }
            sleep(1)
            snap("33-after-insert-last")
            // Keyboard Dictate should open flowdictate://dictate and start listening.
            let dictateButtons = app.buttons.matching(identifier: "Dictate").allElementsBoundByIndex.filter { $0.isHittable }
            if let keyboardDictate = dictateButtons.max(by: { $0.frame.minY < $1.frame.minY }) {
                keyboardDictate.tap()
                for _ in 0..<3 { if acceptSystemAlert(timeout: 2) { sleep(1) } }
                sleep(3)
                snap("34-after-keyboard-dictate")
                let started = app.buttons["Stop"].exists
                note("Keyboard Dictate opened the app and started listening: \(started)")
                if started { app.buttons["Stop"].tap(); sleep(4) }
                snap("35-after-stop-from-keyboard-session")
            }
        }

        // B. Turn on Full Access and look again.
        _ = openKeyboardSettings(settings)
        var fullAccess = false
        if tap(settings, "Flow") {
            let toggle = settings.switches.firstMatch
            if toggle.waitForExistence(timeout: 3) {
                toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
                let allow = settings.alerts.buttons["Allow"]
                if allow.waitForExistence(timeout: 3) { allow.tap() }
                sleep(1)
                fullAccess = (toggle.value as? String) == "1"
            }
            snap("40-full-access")
        }
        let shownOn = showFlowKeyboard(app, tag: "b-fullaccess-on")
        note("Full Access ON (\(fullAccess)): Flow keyboard visible: \(shownOn)")
    }

    /// Keyboard hand-off: the app stores a finished result (App Group file + clipboard marker + signal, via the
    /// FD_HANDOFF_TEST hook) while the Flow keyboard is showing in the "try the keyboard" field; the keyboard should
    /// insert it. Informational: notes what happened and screenshots it (the simulator may not share the App Group).
    func test4_KeyboardHandoff() {
        let app = XCUIApplication()
        app.launchEnvironment["FD_HANDOFF_TEST"] = "Handoff test text from Flow Dictate."
        let shown = showFlowKeyboard(app, tag: "handoff")
        note("Flow keyboard visible: \(shown)")
        guard shown else { return }
        sleep(12)
        snap("50-handoff-after-wait")
        let field = app.descendants(matching: .any)["tryField"]
        let value = (field.value as? String) ?? ""
        let inserted = value.contains("Handoff test text")
        note("Hand-off result inserted into the field: \(inserted); field value: \(value)")
    }

    private func openKeyboardSettings(_ settings: XCUIApplication) -> String {
        settings.terminate()
        settings.launch()
        sleep(2)
        var path: [String] = []
        for step in ["General", "Keyboard", "Keyboards"] where tap(settings, step) { path.append(step) }
        return path.joined(separator: " > ")
    }

    /// Opens the app's try-it field and cycles keyboards until the Flow keyboard (its Menu button) shows.
    private func showFlowKeyboard(_ app: XCUIApplication, tag: String) -> Bool {
        app.terminate()
        app.launch()
        let field = app.descendants(matching: .any)["tryField"]
        if field.waitForExistence(timeout: 5) { field.tap() }
        sleep(2)
        snap("30-\(tag)-keyboard-start")
        var visible = app.buttons["Menu"].exists
        var switches = 0
        while !visible && switches < 4 {
            let next = app.buttons["Next keyboard"]
            guard next.exists else { break }
            next.tap()
            switches += 1
            sleep(3)
            snap("31-\(tag)-switch-\(switches)")
            visible = app.buttons["Menu"].exists
        }
        snap("32-\(tag)-final")
        return visible
    }

    // MARK: - Helpers

    private func snap(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = env["SCREENSHOT_DIR"] {
            let url = URL(fileURLWithPath: dir, isDirectory: true)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try? shot.pngRepresentation.write(to: url.appendingPathComponent(name + ".png"))
        }
    }

    private func note(_ text: String) {
        print("FLOWTEST: " + text)
        let attachment = XCTAttachment(string: text)
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = env["SCREENSHOT_DIR"] {
            let url = URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent("notes.txt")
            let line = text + "\n"
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(Data(line.utf8))
                try? handle.close()
            } else {
                try? line.write(to: url, atomically: true, encoding: .utf8)
            }
        }
    }

    /// Accepts a system permission alert (speech, microphone) if one is showing.
    @discardableResult
    private func acceptSystemAlert(timeout: TimeInterval = 0) -> Bool {
        let alert = springboard.alerts.firstMatch
        guard timeout > 0 ? alert.waitForExistence(timeout: timeout) : alert.exists else { return false }
        for label in ["Allow", "OK", "Allow While Using App"] {
            let button = alert.buttons[label]
            if button.exists { button.tap(); return true }
        }
        return false
    }

    /// Taps the first hittable element whose label starts with text, scrolling if needed.
    @discardableResult
    private func tap(_ app: XCUIApplication, _ text: String) -> Bool {
        let predicate = NSPredicate(format: "label BEGINSWITH %@", text)
        for attempt in 0..<5 {
            _ = app.descendants(matching: .any).matching(predicate).firstMatch.waitForExistence(timeout: attempt == 0 ? 5 : 1)
            for kind in [XCUIElement.ElementType.cell, .button, .staticText] {
                for element in app.descendants(matching: kind).matching(predicate).allElementsBoundByIndex where element.isHittable {
                    element.tap()
                    sleep(2)
                    return true
                }
            }
            app.swipeUp()
        }
        return false
    }
}
