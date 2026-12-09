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

    func test3_FlowKeyboard() {
        // 1. Enable the keyboard in Settings.
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        sleep(2)
        var path: [String] = []
        if tap(settings, "General") { path.append("General") }
        if tap(settings, "Keyboard") { path.append("Keyboard") }
        if tap(settings, "Keyboards") { path.append("Keyboards") }
        snap("20-settings-keyboards")
        var added = false
        if tap(settings, "Add New Keyboard") {
            snap("21-add-new-keyboard")
            added = tap(settings, "Flow")
            sleep(2)
            snap("22-after-adding-flow")
        }
        var fullAccess = false
        if tap(settings, "Flow") {
            let toggle = settings.switches.firstMatch
            if toggle.waitForExistence(timeout: 3) {
                toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
                let allow = settings.alerts.buttons["Allow"]
                if allow.waitForExistence(timeout: 3) { allow.tap(); fullAccess = true }
                sleep(1)
            }
            snap("23-full-access")
        }
        note("Settings path: \(path.joined(separator: " > ")); Flow added: \(added); Full Access tapped: \(fullAccess)")

        // 2. Open the app's try-it field and cycle keyboards until Flow shows.
        let app = XCUIApplication()
        app.launch()
        let field = app.descendants(matching: .any)["tryField"]
        if field.waitForExistence(timeout: 5) { field.tap() }
        sleep(2)
        snap("30-keyboard-default")
        var flowVisible = app.buttons["Insert last"].exists
        var switches = 0
        while !flowVisible && switches < 5 {
            let next = app.buttons["Next keyboard"]
            guard next.exists else { break }
            next.tap()
            switches += 1
            sleep(2)
            snap("31-keyboard-switch-\(switches)")
            flowVisible = app.buttons["Insert last"].exists
        }
        snap("32-flow-keyboard")
        note("Flow keyboard detected via accessibility: \(flowVisible) after \(switches) switches")

        // 3. Insert last (empty or last dictation) to prove the keyboard reacts.
        let insert = app.buttons["Insert last"]
        if insert.exists {
            insert.tap()
            sleep(1)
            snap("33-after-insert-last")
        }

        // 4. Keyboard Dictate button: should open flowdictate://dictate (responder-chain openURL)
        //    and start a dictation session in the app.
        let dictateButtons = app.buttons.matching(identifier: "Dictate").allElementsBoundByIndex.filter { $0.isHittable }
        if let keyboardDictate = dictateButtons.max(by: { $0.frame.minY < $1.frame.minY }), flowVisible {
            keyboardDictate.tap()
            for _ in 0..<3 { if acceptSystemAlert(timeout: 2) { sleep(1) } }
            sleep(3)
            snap("34-after-keyboard-dictate")
            let started = app.buttons["Stop"].exists || app.buttons["Stop & insert"].exists
            note("Keyboard Dictate opened the app and started listening: (started)")
            if app.buttons["Stop"].exists { app.buttons["Stop"].tap(); sleep(3) }
        }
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
