import XCTest

@testable import iVM

/// The two guards that keep a start from ending the whole app: the JIT policy
/// for iOS versions that block or mis-report executable pages, and the RAM
/// pre-flight against the process memory budget.
final class BootSafetyTests: XCTestCase {

    // MARK: - JIT policy

    func testJITIsAllowedOnOlderIOSDevices() {
        XCTAssertNil(JITSupport.systemRefusal(
            version: OperatingSystemVersion(majorVersion: 17, minorVersion: 5, patchVersion: 0),
            isSimulator: false
        ))
        XCTAssertNil(JITSupport.systemRefusal(
            version: OperatingSystemVersion(majorVersion: 18, minorVersion: 3, patchVersion: 1),
            isSimulator: false
        ))
    }

    func testJITIsRefusedOnIOS184AndLaterDevices() {
        let versions = [
            OperatingSystemVersion(majorVersion: 18, minorVersion: 4, patchVersion: 0),
            OperatingSystemVersion(majorVersion: 18, minorVersion: 6, patchVersion: 2),
            OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0),
        ]
        for version in versions {
            let refusal = JITSupport.systemRefusal(version: version, isSimulator: false)
            XCTAssertNotNil(refusal, "iOS \(version.majorVersion).\(version.minorVersion) must not run the translator")
            XCTAssertTrue(
                refusal?.contains("iOS \(version.majorVersion).\(version.minorVersion)") == true,
                "the message must name the system: \(refusal ?? "nil")"
            )
        }
    }

    func testSimulatorStillExercisesTheJITOnAnyVersion() {
        XCTAssertNil(JITSupport.systemRefusal(
            version: OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0),
            isSimulator: true
        ), "the simulator runs on the macOS kernel; the unit tests need the JIT path")
    }

    func testBlockedBySystemExplainsThatNoEnablerHelps() {
        let diagnosis = JITSupport.Diagnosis.blockedBySystem("iOS 26.0 blocks it.")
        XCTAssertFalse(diagnosis.isAvailable)
        XCTAssertTrue(diagnosis.sentence.contains("iOS 26.0 blocks it."))
        XCTAssertTrue(diagnosis.sentence.contains("No entitlement or JIT enabler"))
    }

    // MARK: - RAM pre-flight

    private let megabyte = 1024 * 1024

    func testRAMFitsWhenTheProcessBudgetAllowsIt() {
        XCTAssertNil(MemoryBudget.refusalMessage(
            requestedBytes: 64 * megabyte,
            availableBytes: 256 * megabyte
        ))
    }

    func testRAMIsRefusedWithASettingToLowerWhenTheBudgetIsTooSmall() {
        let message = MemoryBudget.refusalMessage(
            requestedBytes: 512 * megabyte,
            availableBytes: 200 * megabyte
        )
        XCTAssertNotNil(message)
        XCTAssertTrue(message?.contains("512 MB") == true, message ?? "")
        XCTAssertTrue(message?.contains("Settings") == true, message ?? "")
        XCTAssertTrue(message?.contains("32 to 512 MB") == true, message ?? "")
    }

    func testHeadroomIsCountedAgainstTheBudget() {
        // 40 MB of RAM on a 60 MB budget leaves less than the 32 MB headroom.
        XCTAssertNotNil(MemoryBudget.refusalMessage(
            requestedBytes: 40 * megabyte,
            availableBytes: 60 * megabyte
        ))
        // 20 MB of RAM fits: 20 + 32 = 52 <= 60.
        XCTAssertNil(MemoryBudget.refusalMessage(
            requestedBytes: 20 * megabyte,
            availableBytes: 60 * megabyte
        ))
    }

    func testUnknownBudgetDoesNotRefuse() {
        XCTAssertNil(MemoryBudget.refusalMessage(requestedBytes: 512 * megabyte, availableBytes: nil))
    }

    func testDeviceMemoryTextIsReadable() {
        let text = MemoryBudget.deviceMemoryText
        XCTAssertTrue(text.hasSuffix(" GB"), "got: \(text)")
    }
}
