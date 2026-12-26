import XCTest

@testable import iVM

/// Step 3 wired QEMU behind MachineSession and the create flow. These tests
/// cover the parts that decide what an x86-64 machine is and what it asks QEMU
/// to do, without starting QEMU (which needs a device and can run only once
/// per app launch).
final class QEMUMachineTests: XCTestCase {

    // MARK: - MachineSpec

    func testMemoryRangesFollowTheArchitecture() {
        XCTAssertEqual(MachineSpec.memoryRange(for: .riscv32), 32...512)
        XCTAssertEqual(MachineSpec.memoryStep(for: .riscv32), 32)
        XCTAssertEqual(MachineSpec.memoryRange(for: .x86_64), 512...4096)
        XCTAssertEqual(MachineSpec.memoryStep(for: .x86_64), 512)
        XCTAssertEqual(MachineSpec.defaultMemoryMB(for: .x86_64), 2048)
        XCTAssertEqual(MachineSpec.defaultMemoryMB(for: .riscv32), 64)
        XCTAssertTrue(Architecture.x86_64.runsOnQEMU)
        XCTAssertFalse(Architecture.riscv32.runsOnQEMU)
        XCTAssertTrue(Architecture.riscv32.supportsSnapshots)
        XCTAssertFalse(Architecture.x86_64.supportsSnapshots)
    }

    func testAnX86RecordDecodesWithItsOwnDefaultsAndClamp() throws {
        let bare = Data(#"{"architecture":"x86_64"}"#.utf8)
        let spec = try JSONDecoder().decode(MachineSpec.self, from: bare)
        XCTAssertEqual(spec.memoryMB, 2048, "an x86-64 record with no memory gets the installer default")
        XCTAssertEqual(spec.firmware, .uefi)

        let tooBig = Data(#"{"architecture":"x86_64","memoryMB":65536,"firmware":"bios"}"#.utf8)
        let clamped = try JSONDecoder().decode(MachineSpec.self, from: tooBig)
        XCTAssertEqual(clamped.memoryMB, 4096)
        XCTAssertEqual(clamped.firmware, .bios)

        let rv32 = Data(#"{"architecture":"riscv32","memoryMB":2048}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(MachineSpec.self, from: rv32).memoryMB, 512, "RV32 keeps its own ceiling")
    }

    func testFirmwareSurvivesASaveAndReload() throws {
        var spec = MachineSpec()
        spec.architecture = .x86_64
        spec.firmware = .bios
        let restored = try JSONDecoder().decode(MachineSpec.self, from: JSONEncoder().encode(spec))
        XCTAssertEqual(restored.firmware, .bios)
        XCTAssertEqual(restored.architecture, .x86_64)
    }

    // MARK: - Memory budget

    func testTheRefusalNamesTheArchitectureRange() {
        let rv32 = MemoryBudget.refusalMessage(requestedBytes: 512 * 1024 * 1024, availableBytes: 64 * 1024 * 1024)
        XCTAssertNotNil(rv32)
        XCTAssertTrue(rv32?.contains("from 32 to 512 MB in 32 MB steps") == true, rv32 ?? "")
        let x86 = MemoryBudget.refusalMessage(
            requestedBytes: 4096 * 1024 * 1024,
            availableBytes: 64 * 1024 * 1024,
            range: MachineSpec.memoryRange(for: .x86_64),
            step: MachineSpec.memoryStep(for: .x86_64)
        )
        XCTAssertNotNil(x86)
        XCTAssertTrue(x86?.contains("4096 MB") == true, x86 ?? "")
        XCTAssertTrue(x86?.contains("from 512 to 4096 MB in 512 MB steps") == true, x86 ?? "")
    }

    // MARK: - Create flow

    func testChoosingX86MovesTheDraftToTheInstallerPath() {
        var draft = CreateDraft()
        draft.chooseMode(.emulate)
        draft.choosePath(.customProgram)
        XCTAssertEqual(draft.memoryMB, 64)

        draft.chooseArchitecture(.x86_64)
        XCTAssertEqual(draft.path, .existingOS, "x86-64 boots an installer ISO, not a custom RV32 program")
        XCTAssertEqual(draft.memoryMB, 2048)
        XCTAssertEqual(draft.memoryRange, 512...4096)
        XCTAssertEqual(draft.memoryStep, 512)
        XCTAssertEqual(draft.bootSource, .disc)
        XCTAssertEqual(draft.firmware, .uefi)
        XCTAssertEqual(draft.diskSize, .gb2)

        draft.choosePath(.customProgram)
        XCTAssertEqual(draft.path, .existingOS, "the program path is refused for x86-64")
        draft.attachProgram(url: URL(fileURLWithPath: "/tmp/kernel.bin"))
        XCTAssertNil(draft.importedURL)
    }

    func testX86NeedsOnlyAReadableISO() {
        var draft = CreateDraft()
        draft.chooseMode(.emulate)
        draft.chooseArchitecture(.x86_64)
        XCTAssertFalse(draft.canContinue(from: .third))
        XCTAssertTrue(draft.blockingHint(for: .third)?.contains("installer ISO") == true)

        let iso = makeDisc(bootable: true, label: "WINDOWS 11")
        draft.attachDisc(url: URL(fileURLWithPath: "/tmp/win11.iso"), info: iso)
        XCTAssertTrue(draft.canContinue(from: .third), "QEMU boots PC media the RV32 loader refuses")
        XCTAssertTrue(draft.canCreate)
        XCTAssertEqual(draft.bootDetail, "WINDOWS 11 · installer ISO · x86-64")
        let spec = draft.makeSpec()
        XCTAssertEqual(spec.architecture, .x86_64)
        XCTAssertEqual(spec.memoryMB, 2048)
        XCTAssertEqual(spec.firmware, .uefi)
        XCTAssertEqual(spec.bootSource, .disc)
        XCTAssertFalse(spec.usesDemoFirmware)
        XCTAssertFalse(spec.wantsJIT)
    }

    func testMovingBackToRV32RestoresItsDefaults() {
        var draft = CreateDraft()
        draft.chooseMode(.emulate)
        draft.chooseArchitecture(.x86_64)
        draft.chooseArchitecture(.riscv32)
        XCTAssertEqual(draft.memoryMB, 64)
        XCTAssertEqual(draft.memoryRange, 32...512)
        XCTAssertEqual(draft.makeSpec().architecture, .riscv32)
        XCTAssertEqual(draft.makeSpec().memoryMB, 64)
    }

    func testARM64CannotBeChosen() {
        var draft = CreateDraft()
        draft.chooseMode(.emulate)
        draft.chooseArchitecture(.arm64)
        XCTAssertEqual(draft.architecture, .riscv32)
    }

    func testSimulateAndTeleoperateDropTheX86Choice() {
        var draft = CreateDraft()
        draft.chooseMode(.emulate)
        draft.chooseArchitecture(.x86_64)
        draft.chooseMode(.simulate)
        XCTAssertEqual(draft.architecture, .riscv32)
        XCTAssertEqual(draft.memoryMB, 64)

        draft.chooseMode(.emulate)
        draft.chooseArchitecture(.x86_64)
        draft.chooseMode(.teleoperate)
        XCTAssertEqual(draft.architecture, .riscv32)
        XCTAssertEqual(draft.memoryMB, 64)
    }

    func testAPCInstallerDiscMovesTheDraftToX86() {
        var draft = CreateDraft()
        draft.chooseMode(.emulate)
        let windows = makeDisc(
            bootable: true,
            label: "CCCOMA_X64FRE_EN-GB_DV9",
            files: [
                DiscFile(path: "bootmgr", size: 400_000),
                DiscFile(path: "sources/install.wim", size: 4_000_000),
            ],
            bootArchitecture: .flat
        )
        XCTAssertEqual(windows.guestMedia, .windows)
        XCTAssertTrue(windows.bootable)
        XCTAssertFalse(windows.bootsOnThisEngine, "this is what the RV32 media page refuses")
        draft.attachDisc(url: URL(fileURLWithPath: "/tmp/win.iso"), info: windows)
        XCTAssertEqual(draft.architecture, .riscv32, "adoption is a separate, explicit step")

        draft.adoptDiscIfPCInstaller(windows)

        XCTAssertEqual(draft.architecture, .x86_64)
        XCTAssertEqual(draft.path, .existingOS)
        XCTAssertEqual(draft.memoryMB, 2048)
        XCTAssertEqual(draft.bootSource, .disc)
        XCTAssertTrue(draft.canContinue(from: .third))
        XCTAssertTrue(draft.canCreate)
        XCTAssertEqual(draft.makeSpec().architecture, .x86_64)
    }

    func testARV32DiscDoesNotMoveTheDraftToX86() {
        var draft = CreateDraft()
        draft.chooseMode(.emulate)
        let riscv = makeDisc(bootable: true, label: "MYOS")
        draft.attachDisc(url: URL(fileURLWithPath: "/tmp/myos.iso"), info: riscv)

        draft.adoptDiscIfPCInstaller(riscv)

        XCTAssertEqual(draft.architecture, .riscv32)
        XCTAssertEqual(draft.memoryMB, 64)
    }

    func testAnARM64DiscDoesNotMoveTheDraftToX86() {
        var draft = CreateDraft()
        draft.chooseMode(.emulate)
        let arm = makeDisc(bootable: true, label: "ARM64 LINUX", bootArchitecture: .aarch64)
        draft.attachDisc(url: URL(fileURLWithPath: "/tmp/arm.iso"), info: arm)

        draft.adoptDiscIfPCInstaller(arm)

        XCTAssertEqual(draft.architecture, .riscv32, "an ARM64 ISO cannot run on x86-64 either")
    }

    func testX86ReviewNamesTheQEMUEngineAndWarnsAboutLowRAM() {
        var draft = CreateDraft()
        draft.chooseMode(.emulate)
        draft.chooseArchitecture(.x86_64)
        draft.memoryMB = 512
        let iso = makeDisc(bootable: true, label: "UBUNTU 24.04")
        draft.attachDisc(url: URL(fileURLWithPath: "/tmp/ubuntu.iso"), info: iso)

        let labels = draft.summaryRows.map(\.label)
        XCTAssertEqual(labels, ["Mode", "CPU", "Memory", "Firmware", "Disk", "Engine", "Boots"])
        XCTAssertTrue(draft.summaryRows.contains { $0.label == "CPU" && $0.value == "x86-64 · 1 vCPU" })
        XCTAssertTrue(draft.warnings.contains { $0.contains("below the 2048 MB") }, "\(draft.warnings)")
        XCTAssertTrue(draft.warnings.contains { $0.contains("TCI") }, "\(draft.warnings)")
    }

    // MARK: - QEMU command line

    func testQEMUArgumentsCarryNameMemoryAndMonitor() {
        let arguments = QEMUEngine.arguments(
            qemuDirectory: URL(fileURLWithPath: "/fw"),
            name: "iVM: Windows",
            memoryMB: 2048,
            isoPath: "/m/win.iso",
            diskPath: "/m/disk.img",
            firmware: .uefi(varsPath: "/m/efivars.fd"),
            vncDisplay: 1,
            monitorPort: 5902,
            serialPath: "/m/qemu-serial.log"
        )
        func value(after flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        XCTAssertEqual(value(after: "-m"), "2048")
        XCTAssertEqual(value(after: "-name"), "iVM: Windows")
        XCTAssertEqual(value(after: "-monitor"), "tcp:127.0.0.1:5902,server=on,wait=off")
        XCTAssertTrue(arguments.contains("if=pflash,format=raw,unit=1,file=/m/efivars.fd"))
        XCTAssertTrue(arguments.contains { $0.contains("file=/m/win.iso") && $0.contains("readonly=on") })
        XCTAssertTrue(arguments.contains { $0.contains("file=/m/disk.img") && !$0.contains("readonly=on") })
    }

    func testMonitorCommandsAreTheHMPWords() {
        XCTAssertEqual(QEMUEngine.monitorCommand(.pause), "stop\n")
        XCTAssertEqual(QEMUEngine.monitorCommand(.resume), "cont\n")
        XCTAssertEqual(QEMUEngine.monitorCommand(.stop), "quit\n")
    }

    // MARK: - QEMU launch and files

    func testAnX86MachineBuildsALaunchFromItsFolder() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let spec = x86Spec(memoryMB: 3072)
        let machine = VirtualMachine(id: UUID(), name: "Windows", createdAt: Date(), spec: spec, folder: folder)

        XCTAssertNil(machine.makeQEMULaunch()?.iso, "no ISO yet")
        XCTAssertNil(machine.makeQEMULaunch()?.disk, "no disk yet")
        XCTAssertNil(machine.loadBootImage(), "an x86-64 machine must never load boot.bin into RV32")
        XCTAssertTrue(machine.provenance.contains("no installer ISO"))

        try Data([1, 2, 3]).write(to: machine.discURL)
        try QEMUSpikeMedia.makeSparseDisk(at: machine.diskURL, bytes: 4096)

        let launch = try XCTUnwrap(machine.makeQEMULaunch())
        XCTAssertEqual(launch.name, "iVM: Windows")
        XCTAssertEqual(launch.memoryMB, 3072)
        XCTAssertEqual(launch.iso, machine.discURL)
        XCTAssertEqual(launch.disk, machine.diskURL)
        XCTAssertEqual(launch.firmware, .uefi)
        XCTAssertEqual(launch.uefiVars, machine.varsURL)
        XCTAssertEqual(launch.logDirectory, folder)
        XCTAssertTrue(machine.hasDisc)
        XCTAssertTrue(machine.hasDisk)
        XCTAssertTrue(machine.provenance.contains("UEFI"), machine.provenance)

        machine.spec.firmware = .bios
        XCTAssertNil(machine.makeQEMULaunch()?.uefiVars, "SeaBIOS has no settings file")
    }

    func testAnX86MachineDoesNotLoadItsIsoIntoTheRV32Loader() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let machine = VirtualMachine(id: UUID(), name: "x86", createdAt: Date(), spec: x86Spec(), folder: folder)
        try Data(repeating: 0, count: 2048).write(to: machine.discURL)
        XCTAssertNil(machine.loadDisc(), "QEMU opens the ISO itself; the RV32 parser must not map it")
    }

    func testAnRV32MachineHasNoQEMULaunch() {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let machine = VirtualMachine(id: UUID(), name: "RV32", createdAt: Date(), spec: MachineSpec(), folder: folder)
        XCTAssertNil(machine.makeQEMULaunch())
    }

    func testAnX86MachineCannotSaveSnapshots() async {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let machine = VirtualMachine(id: UUID(), name: "Windows", createdAt: Date(), spec: x86Spec(), folder: folder)
        do {
            _ = try await machine.saveState(named: "Snap")
            XCTFail("an x86-64 machine has no saved states")
        } catch let error as SnapshotError {
            XCTAssertEqual(error, .unsupported)
            XCTAssertEqual(error.errorDescription, SnapshotError.unsupported.errorDescription)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    // MARK: - MachineSession wiring

    func testX86SessionUsesTheQEMUEngineKind() {
        let session = MachineSession(spec: x86Spec(), bootImage: { nil })
        XCTAssertEqual(session.engineKind, .qemu)
        XCTAssertEqual(session.engineKind.symbol, "pc")
        XCTAssertEqual(session.engineName, "Emulate · QEMU x86-64 · TCI")
        XCTAssertEqual(session.state, .stopped)
    }

    /// The simulator has no QEMU framework, so Start deterministically fails
    /// at the engine's first check. This covers the whole start path:
    /// launch, engine failure, state mirror and the halt reason the console
    /// shows. On a device the framework is staged and this check is skipped.
    func testQEMUFrameworkFailureIsMirroredIntoTheSession() throws {
#if targetEnvironment(simulator)
        let session = MachineSession(
            spec: x86Spec(),
            bootImage: { nil },
            qemu: QEMUEngine(),
            qemuLaunch: {
                QEMUEngine.Launch(
                    name: "iVM: Test",
                    memoryMB: 2048,
                    iso: nil,
                    disk: nil,
                    firmware: .bios,
                    uefiVars: nil,
                    logDirectory: nil
                )
            }
        )
        session.start()
        XCTAssertEqual(session.state, .running)
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if case .halted = session.state { break }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        guard case .halted(let reason) = session.state else {
            return XCTFail("expected halted, got \(session.state)")
        }
        XCTAssertEqual(reason, "QEMU: qemu-x86_64-softmmu.framework is not in this build")
#else
        throw XCTSkip("QEMU's framework is staged on a device; the simulator failure does not apply")
#endif
    }

    func testStartingWithoutALaunchHaltsWithAMessageInsteadOfStartingQEMU() {
        let session = MachineSession(
            spec: x86Spec(),
            bootImage: { nil },
            qemu: QEMUEngine(),
            qemuLaunch: { nil }
        )
        session.start()
        guard case .halted(let reason) = session.state else {
            return XCTFail("expected halted, got \(session.state)")
        }
        XCTAssertTrue(reason.contains("no media attached"), reason)
        session.stop()
    }

    func testAnX86SessionRefusesSnapshotsBeforeRunning() async {
        let session = MachineSession(spec: x86Spec(), bootImage: { nil }, qemu: QEMUEngine())
        do {
            _ = try await session.saveState(named: "Snap")
            XCTFail("x86-64 has no saved states")
        } catch let error as SnapshotError {
            XCTAssertEqual(error, .unsupported)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    // MARK: - Helpers

    private func x86Spec(memoryMB: Int = 2048) -> MachineSpec {
        var spec = MachineSpec()
        spec.mode = .emulate
        spec.architecture = .x86_64
        spec.memoryMB = memoryMB
        return spec
    }

    private func temporaryFolder() -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ivm-x86-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func makeDisc(
        bootable: Bool,
        label: String,
        files: [DiscFile] = [],
        bootArchitecture: DiscInfo.BootArchitecture? = nil
    ) -> DiscInfo {
        DiscInfo(
            format: .iso9660,
            volumeLabel: label,
            sectorSize: 2048,
            sectorCount: 24,
            files: files,
            bootable: bootable,
            bootEntries: [
                DiscBootEntry(
                    platform: "x86",
                    mediaType: 0,
                    loadSegment: 0x7C0,
                    sectorCount: 4,
                    loadLBA: 20,
                    bootable: bootable
                ),
            ],
            summary: "",
            bootImageKind: .flat,
            bootArchitecture: bootArchitecture,
            preferredBootIndex: 0,
            bootImageBytes: bootable ? 2048 : nil
        )
    }
}
