import XCTest

/// Drives the real app in a simulator: create a machine, open its console,
/// wait for the firmware banner, type, and expect the echo back in upper case.
///
/// This is the only test that exercises every layer at once — SwiftUI, the
/// library store, the session thread and the CPU.
final class LibrarySmokeTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testCreateBootAndType() {
        let app = XCUIApplication()
        app.launch()

        // 1. Create a machine.
        let newMachine = app.buttons["New machine"]
        XCTAssertTrue(newMachine.waitForExistence(timeout: 10), "the + button never appeared")
        newMachine.tap()

        let nameField = app.textFields.firstMatch
        XCTAssertTrue(nameField.waitForExistence(timeout: 10), "the name field never appeared")
        nameField.tap()
        nameField.typeText("Smoke Test")

        app.buttons["Create"].tap()

        // 2. It shows up in the library.
        let card = app.staticTexts["Smoke Test"]
        XCTAssertTrue(card.waitForExistence(timeout: 10), "the machine card never appeared")
        attach("library")

        // 3. Open the console; the firmware boots on its own.
        card.tap()

        let banner = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS %@", "iVM core")
        ).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 30), "the firmware never printed its banner")
        XCTAssertFalse(
            app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "JIT capable")).firstMatch.exists,
            "the engine strip must say whether code is translated, not that it could be"
        )

        // The strip must name what is actually running the guest: either the
        // ARM64 translator or the interpreter, never a vague "JIT capable".
        let engine = app.staticTexts.containing(
            NSPredicate(format: "label BEGINSWITH %@", "Emulate ·")
        ).firstMatch
        XCTAssertTrue(engine.waitForExistence(timeout: 5), "the console never showed its engine")
        attach("console")

        // 4. Type, and expect the echo back in upper case.
        app.typeText("hello")

        let echo = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS %@", "HELLO")
        ).firstMatch
        XCTAssertTrue(echo.waitForExistence(timeout: 30), "typed input never came back")
        attach("echo")
    }

    /// The document route, driven through the same queue the scene uses. A UI
    /// test cannot tap a file in Files, but it can hand the app the URL.
    func testFileOpenRouteShowsTheCreateSheet() {
        let app = XCUIApplication()
        app.launchArguments += ["-IVMOpenURL", "file:///tmp/ivm-missing-disc.iso"]
        app.launch()

        XCTAssertTrue(
            app.navigationBars["New Machine"].waitForExistence(timeout: 10),
            "the opened file never reached the create sheet"
        )
        XCTAssertTrue(
            app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "could not be read as a disc image"))
                .firstMatch.waitForExistence(timeout: 5),
            "the sheet did not report the unreadable file"
        )
        attach("open-route")
        app.buttons["Cancel"].tap()
    }

    /// The info button used to be the one screen nothing opened: a crash there
    /// would never show up in the create flow.
    func testAboutSheetOpens() {
        let app = XCUIApplication()
        app.launch()

        let info = app.buttons["About iVM"]
        XCTAssertTrue(info.waitForExistence(timeout: 10), "the info button never appeared")
        info.tap()

        XCTAssertTrue(
            app.navigationBars["About iVM"].waitForExistence(timeout: 5),
            "tapping info did not present About"
        )
        XCTAssertTrue(
            app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "iOS Virtual Machine")).firstMatch.exists,
            "About opened without its version line"
        )
        attach("about")

        app.buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["iVM"].waitForExistence(timeout: 5), "About did not dismiss")
    }

    /// The mode picker is the app's honest answer to "why can't it do what UTM
    /// does". The unavailable rows have to be visible and genuinely disabled.
    func testModePickerShowsDisabledModes() {
        let app = XCUIApplication()
        app.launch()

        let newMachine = app.buttons["New machine"]
        XCTAssertTrue(newMachine.waitForExistence(timeout: 10))
        newMachine.tap()

        let virtualise = app.buttons.containing(
            NSPredicate(format: "label BEGINSWITH %@", "Virtualise")
        ).firstMatch
        XCTAssertTrue(virtualise.waitForExistence(timeout: 10), "Virtualise is missing from the mode list")
        XCTAssertFalse(virtualise.isEnabled, "Virtualise must not be selectable on iOS")

        let teleoperate = app.buttons.containing(
            NSPredicate(format: "label BEGINSWITH %@", "Teleoperate")
        ).firstMatch
        XCTAssertTrue(teleoperate.exists, "Teleoperate is missing from the mode list")
        XCTAssertFalse(teleoperate.isEnabled)

        let simulate = app.buttons.containing(
            NSPredicate(format: "label BEGINSWITH %@", "Simulate")
        ).firstMatch
        XCTAssertTrue(simulate.isEnabled, "Simulate is implemented and must be selectable")

        attach("modes")
        app.buttons["Cancel"].tap()
    }

    private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
