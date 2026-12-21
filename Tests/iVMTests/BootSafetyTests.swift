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

    func testRestoreRefusalSaysToFreeMemoryNotLowerRAM() {
        let message = MemoryBudget.restoreRefusalMessage(
            requestedBytes: 512 * megabyte,
            availableBytes: 200 * megabyte
        )
        XCTAssertNotNil(message)
        XCTAssertTrue(message?.contains("saved state") == true, message ?? "")
        XCTAssertTrue(message?.contains("Close other apps") == true, message ?? "")
        XCTAssertFalse(message?.contains("lower RAM") == true, message ?? "")
    }

    // MARK: - Oversized boot.bin

    func testOversizedBootBinaryIsReportedBeforeItIsRead() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ivm-boot-file-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        var spec = MachineSpec()
        spec.mode = .emulate
        spec.bootSource = .image
        let machine = VirtualMachine(id: UUID(), name: "Big", createdAt: Date(), spec: spec, folder: directory)

        FileManager.default.createFile(atPath: machine.bootImageURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: machine.bootImageURL)
        try handle.truncate(atOffset: UInt64(BootImage.maximumBytes) + 1)
        try handle.close()

        let problem = machine.bootImageProblem()
        XCTAssertNotNil(problem)
        XCTAssertTrue(problem?.contains("64 MB") == true, problem ?? "")
        XCTAssertNil(machine.loadBootImage(), "an oversized boot.bin must not be read into memory")
    }

    func testASessionWithABootImageProblemHaltsInsteadOfStarting() {
        var spec = MachineSpec()
        spec.mode = .emulate
        spec.memoryMB = 64
        let session = MachineSession(
            spec: spec,
            bootImage: { [0x13, 0x00, 0x00, 0x00] },
            bootImageProblem: { "boot.bin is 4096 MB. The largest boot image iVM loads is 64 MB." }
        )
        session.start()
        guard case .halted(let reason) = session.state else {
            return XCTFail("expected a halt, got \(session.state)")
        }
        XCTAssertTrue(reason.contains("64 MB"), reason)
    }

    // MARK: - Snapshot header and streaming restore

    func testSavedStateHeaderGivesTheRAMSizeWithoutTheRAM() throws {
        let machine = RV32Machine(image: [0x13, 0x05, 0x70, 0x00], memoryBytes: 4096, enableJIT: false)
        let data = machine.savedState()
        let header = Data(data.prefix(MachineSnapshot.headerBytes))
        XCTAssertEqual(try MachineSnapshot.headerRAMBytes(header), 4096)
        XCTAssertThrowsError(try MachineSnapshot.headerRAMBytes(Data(header.prefix(10))))
    }

    func testRestoreReadsASavedStateFromDiskOneChunkAtATime() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ivm-restore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        // addi a0, x0, 7
        let original = RV32Machine(image: [0x13, 0x05, 0x70, 0x00], memoryBytes: 4096, enableJIT: false)
        XCTAssertNil(original.step())
        let url = directory.appendingPathComponent("state.ivms")
        try original.savedState().write(to: url)

        let restored = try RV32Machine.machine(restoringFrom: url, disc: nil, enableJIT: false)
        XCTAssertEqual(restored.memoryBytes, 4096)
        XCTAssertEqual(restored.programCounter, RV32Machine.ramBase + 4)
        XCTAssertEqual(restored.registerValue(10), 7)

        try Data(original.savedState().dropLast(1)).write(to: url)
        XCTAssertThrowsError(try RV32Machine.machine(restoringFrom: url, disc: nil, enableJIT: false))
    }

    func testFlatBootBytesPassThroughWithoutACopy() throws {
        let bytes: [UInt8] = [0x13, 0x05, 0x70, 0x00]
        XCTAssertEqual(try BootImage.flatImage(from: bytes), bytes)
        XCTAssertThrowsError(try BootImage.flatImage(from: [UInt8]()))
    }
}
