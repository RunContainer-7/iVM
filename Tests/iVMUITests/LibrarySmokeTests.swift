import XCTest

/// Drives the real app in a simulator: walk the five-page create flow, open the
/// console, wait for the firmware banner, type, and expect the echo back in
/// upper case.
///
/// This is the only test that exercises every layer at once — SwiftUI, the
/// wizard, the library store, the session thread and the CPU.
final class LibrarySmokeTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testCreateBootAndType() {
        let app = XCUIApplication()
        app.launch()

        // 1. Create a machine through the five pages.
        let newMachine = app.buttons["New machine"]
        XCTAssertTrue(newMachine.waitForExistence(timeout: 10), "the + button never appeared")
        newMachine.tap()

        XCTAssertTrue(
            app.staticTexts["Step 1 of 5"].waitForExistence(timeout: 10),
            "the flow did not start on page 1 of 5"
        )

        // Page 1: mode. Emulate is the default.
        advance(app)

        // Page 2: system. A custom program needs no file picker.
        let custom = app.buttons["A custom OS or program"]
        XCTAssertTrue(custom.waitForExistence(timeout: 5), "the system page is missing its choices")
        custom.tap()
        advance(app)

        // Page 3: media. The bundled firmware is selected, so continue.
        advance(app)

        // Page 4: hardware.
        advance(app)

        // Page 5: review.
        let nameField = app.textFields.firstMatch
        XCTAssertTrue(nameField.waitForExistence(timeout: 5), "the name field never appeared")
        nameField.tap()
        nameField.typeText("Smoke Test")

        app.buttons["Create"].tap()

        // 2. It shows up in the library.
        let card = app.staticTexts["Smoke Test"]
        XCTAssertTrue(card.waitForExistence(timeout: 15), "the machine card never appeared")
        attach("library")

        // 3. Tapping the card opens the overview, not a running machine.
        card.tap()

        XCTAssertTrue(
            app.staticTexts["SYSTEM"].waitForExistence(timeout: 10),
            "the machine card did not open its overview"
        )
        XCTAssertTrue(app.staticTexts["BOOT MEDIUM"].exists, "the overview never showed the medium")
        XCTAssertTrue(app.staticTexts["SNAPSHOTS"].exists, "the overview never showed snapshots")
        attach("overview")

        // The first start shows the control tour once, then powers on.
        let start = app.buttons["Start"]
        XCTAssertTrue(start.waitForExistence(timeout: 5), "the overview has no Start button")
        start.tap()

        let tour = app.buttons["Start the machine"]
        XCTAssertTrue(tour.waitForExistence(timeout: 10), "the first start skipped the control tour")
        attach("controls")
        tour.tap()

        let banner = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS %@", "iVM core")
        ).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 30), "the firmware never printed its banner")

        // The strip must name what is actually running the guest: either the
        // ARM64 translator or the interpreter, never a vague "JIT capable".
        let engine = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Engine: ")
        ).firstMatch
        XCTAssertTrue(engine.waitForExistence(timeout: 5), "the console never showed its engine")
        XCTAssertFalse(engine.label.contains("JIT capable"), "the strip must state what is running")
        XCTAssertTrue(
            engine.label.contains("Interpreter") || engine.label.contains("JIT"),
            "unexpected engine label: \(engine.label)"
        )
        attach("console")

        // 4. Type, and expect the echo back in upper case.
        app.typeText("hello")

        let echo = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS %@", "HELLO")
        ).firstMatch
        XCTAssertTrue(echo.waitForExistence(timeout: 30), "typed input never came back")
        attach("echo")
    }

    /// The mode page is the app's honest answer to "why can't it be fast?".
    /// Virtualise has to be visible, disabled and explained; Teleoperate has
    /// to be usable now that it is a real remote desktop.
    func testModePageShowsTheFourModes() {
        let app = XCUIApplication()
        app.launch()

        let newMachine = app.buttons["New machine"]
        XCTAssertTrue(newMachine.waitForExistence(timeout: 10))
        newMachine.tap()

        let virtualise = app.buttons["Virtualise"]
        XCTAssertTrue(virtualise.waitForExistence(timeout: 10), "Virtualise is missing from the mode list")
        XCTAssertFalse(virtualise.isEnabled, "Virtualise must not be selectable on iOS")

        let emulate = app.buttons["Emulate"]
        XCTAssertTrue(emulate.isEnabled)
        XCTAssertTrue(app.buttons["Simulate"].isEnabled, "Simulate is implemented and must be selectable")
        XCTAssertTrue(app.buttons["Teleoperate"].isEnabled, "Teleoperate is a working remote desktop now")

        app.buttons["Teleoperate"].tap()
        advance(app)

        XCTAssertTrue(
            app.staticTexts["Step 2 of 5"].waitForExistence(timeout: 5),
            "Teleoperate did not advance to its host page"
        )
        XCTAssertTrue(app.staticTexts["Host"].waitForExistence(timeout: 5))
        attach("teleoperate-host")

        app.buttons["Cancel"].tap()
    }

    /// Step 3: the system page offers an x86-64 machine on QEMU, and its
    /// media page asks for an installer ISO instead of the RV32 cards.
    func testCreateFlowOffersX86Machine() {
        let app = XCUIApplication()
        app.launch()

        let newMachine = app.buttons["New machine"]
        XCTAssertTrue(newMachine.waitForExistence(timeout: 10))
        newMachine.tap()
        advance(app)

        let x86 = app.buttons["x86-64 (QEMU)"]
        XCTAssertTrue(x86.waitForExistence(timeout: 5), "the system page is missing the x86-64 choice")
        let arm = app.buttons["ARM64"]
        XCTAssertTrue(arm.exists)
        XCTAssertFalse(arm.isEnabled, "ARM64 has no engine and must stay disabled")
        x86.tap()

        XCTAssertFalse(
            app.buttons["A custom OS or program"].isEnabled,
            "x86-64 boots an installer ISO, not a custom RV32 program"
        )
        advance(app)

        XCTAssertTrue(app.staticTexts["Step 3 of 5"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["INSTALLER ISO"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["HARD DISK"].exists)
        XCTAssertTrue(app.staticTexts["FIRMWARE"].exists)
        XCTAssertFalse(app.buttons["Continue"].isEnabled, "an x86-64 machine needs an installer ISO")
        attach("x86-media")
        app.buttons["Cancel"].tap()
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

    private func advance(_ app: XCUIApplication) {
        let button = app.buttons["Continue"]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "the Continue button is missing")
        button.tap()
    }

    private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
