import XCTest

@testable import iVM

/// The root of the five-page create flow, without SwiftUI. Every rule the
/// wizard enforces is decided here, so it can be tested without a simulator.
final class CreateDraftTests: XCTestCase {

    // MARK: - Shape

    func testEveryModeUsesFivePages() {
        XCTAssertEqual(CreateSlide.count, 5)
        for mode in MachineMode.allCases where mode.isSupported {
            var draft = CreateDraft()
            draft.mode = mode
            XCTAssertEqual(draft.title(for: .review), "Review")
            XCTAssertEqual(draft.slide.number, 1)
            XCTAssertEqual(CreateSlide.review.next, nil)
            XCTAssertEqual(CreateSlide.mode.previous, nil)
        }
    }

    func testTitlesFollowTheMode() {
        var local = CreateDraft()
        local.mode = .emulate
        XCTAssertEqual(local.title(for: .second), "System")
        XCTAssertEqual(local.title(for: .third), "Media")
        XCTAssertEqual(local.title(for: .fourth), "Hardware")

        var remote = CreateDraft()
        remote.mode = .teleoperate
        XCTAssertEqual(remote.title(for: .second), "Host")
        XCTAssertEqual(remote.title(for: .third), "Access")
        XCTAssertEqual(remote.title(for: .fourth), "Display")
    }

    // MARK: - Modes

    func testVirtualiseCannotBeChosen() {
        var draft = CreateDraft()
        draft.chooseMode(.emulate)
        draft.chooseMode(.virtualise)
        XCTAssertEqual(draft.mode, .emulate, "a refused choice must leave the draft alone")
        XCTAssertTrue(draft.canContinue(from: .mode))
    }

    func testSimulateForcesTheProgramPath() {
        var draft = CreateDraft()
        draft.choosePath(.existingOS)
        draft.chooseMode(.simulate)
        XCTAssertEqual(draft.path, .customProgram)
        XCTAssertEqual(draft.mediaKind, .program)
        XCTAssertFalse(draft.canContinue(from: .third), "Simulate needs a program")
    }

    func testEmulateOffersBothPaths() {
        var draft = CreateDraft()
        draft.chooseMode(.emulate)
        draft.choosePath(.existingOS)
        XCTAssertEqual(draft.mediaKind, .disc)
        draft.choosePath(.customProgram)
        XCTAssertEqual(draft.mediaKind, .program)
    }

    // MARK: - Media rules

    func testExistingOSNeedsALoadableDisc() {
        var draft = CreateDraft()
        draft.chooseMode(.emulate)
        draft.choosePath(.existingOS)
        XCTAssertFalse(draft.canContinue(from: .third))
        XCTAssertNotNil(draft.blockingHint(for: .third))

        let disc = makeDisc()
        XCTAssertFalse(disc.canBootEngine)
        draft.attachDisc(url: URL(fileURLWithPath: "/tmp/disc.iso"), info: disc)
        XCTAssertFalse(draft.canContinue(from: .third), "an unloadable catalog is not a boot medium")

        let bootable = makeDisc(bootable: true)
        draft.attachDisc(url: URL(fileURLWithPath: "/tmp/disc.iso"), info: bootable)
        XCTAssertTrue(draft.canContinue(from: .third))
        XCTAssertTrue(draft.canCreate)
        XCTAssertEqual(draft.makeSpec().bootSource, .disc)
    }

    func testCustomProgramDefaultsToTheBundledFirmware() {
        var draft = CreateDraft()
        draft.chooseMode(.emulate)
        draft.choosePath(.customProgram)
        XCTAssertEqual(draft.bootSource, .demo)
        XCTAssertTrue(draft.canContinue(from: .third), "the bundled firmware is always a valid medium")
        XCTAssertEqual(draft.makeSpec().bootSource, .demo)
    }

    func testImportingAProgramSelectsItAndNamesTheMachine() {
        var draft = CreateDraft()
        draft.chooseMode(.emulate)
        draft.choosePath(.customProgram)
        draft.attachProgram(url: URL(fileURLWithPath: "/tmp/hello.bin"))
        XCTAssertEqual(draft.bootSource, .image)
        XCTAssertEqual(draft.name, "hello")
        XCTAssertTrue(draft.canContinue(from: .third))
        XCTAssertEqual(draft.makeSpec().bootSource, .image)
        XCTAssertFalse(draft.makeSpec().usesDemoFirmware)
    }

    func testSwitchingToTeleoperateDropsTheLocalMedium() {
        var draft = CreateDraft()
        draft.chooseMode(.emulate)
        draft.choosePath(.existingOS)
        draft.attachDisc(url: URL(fileURLWithPath: "/tmp/disc.iso"), info: makeDisc(bootable: true))
        XCTAssertTrue(draft.attachesDisc)

        draft.chooseMode(.teleoperate)
        XCTAssertNil(draft.discURL, "a remote desktop must not carry a disc it cannot read")
        XCTAssertNil(draft.discInfo)
        XCTAssertFalse(draft.attachesDisc)
        XCTAssertEqual(draft.makeSpec().bootSource, .demo)
    }

    func testSwitchingToSimulateDropsTheDisc() {
        var draft = CreateDraft()
        draft.chooseMode(.emulate)
        draft.attachDisc(url: URL(fileURLWithPath: "/tmp/disc.iso"), info: makeDisc(bootable: true))
        draft.chooseMode(.simulate)
        XCTAssertNil(draft.discURL, "Simulate has no disc device")
        XCTAssertFalse(draft.attachesDisc)
    }

    func testACustomProgramCanKeepAReadableDisc() {
        var draft = CreateDraft()
        draft.chooseMode(.emulate)
        draft.choosePath(.customProgram)

        let info = makeDisc(bootable: false, label: "DATA")
        draft.attachDisc(url: URL(fileURLWithPath: "/tmp/data.iso"), info: info)

        XCTAssertTrue(draft.attachesDisc, "the guest can read a disc that does not boot")
        XCTAssertTrue(draft.canContinue(from: .third))
        XCTAssertEqual(draft.makeSpec().bootSource, .demo)
        XCTAssertTrue(draft.summaryRows.contains { $0.label == "Disc" }, "the review must not hide the disc")
    }

    // MARK: - A disc as the boot medium

    func testABootableDiscOnTheCustomProgramPathBecomesTheBootMedium() {
        var draft = CreateDraft()
        draft.chooseMode(.emulate)
        draft.choosePath(.customProgram)
        XCTAssertEqual(draft.bootSource, .demo, "with nothing attached the bundled firmware is the medium")

        draft.attachDisc(url: URL(fileURLWithPath: "/tmp/myos.iso"), info: makeDisc(bootable: true, label: "MYOS"))

        XCTAssertEqual(draft.bootSource, .disc, "attaching a bootable ISO must boot it, not the bundled firmware")
        XCTAssertTrue(draft.canContinue(from: .third))
        XCTAssertTrue(draft.canCreate)
        let spec = draft.makeSpec()
        XCTAssertEqual(spec.bootSource, .disc)
        XCTAssertFalse(spec.usesDemoFirmware)
        XCTAssertTrue(draft.bootDetail.contains("El Torito"), "unexpected boot detail: \(draft.bootDetail)")
        XCTAssertFalse(
            draft.summaryRows.contains { $0.label == "Disc" },
            "the disc is the medium that boots, not a second read-only disc"
        )
    }

    func testRechoosingEmulateKeepsAnAttachedBootableDiscAsTheMedium() {
        var draft = CreateDraft()
        draft.chooseMode(.emulate)
        draft.choosePath(.customProgram)
        draft.attachDisc(url: URL(fileURLWithPath: "/tmp/myos.iso"), info: makeDisc(bootable: true, label: "MYOS"))
        XCTAssertEqual(draft.bootSource, .disc)

        draft.chooseMode(.emulate)
        XCTAssertEqual(draft.bootSource, .disc, "re-tapping Emulate must not fall back to the demo firmware")
    }

    func testAnImportedProgramStaysTheBootSourceWhenADiscArrives() {
        var draft = CreateDraft()
        draft.chooseMode(.emulate)
        draft.choosePath(.customProgram)
        draft.attachProgram(url: URL(fileURLWithPath: "/tmp/kernel.bin"))
        draft.attachDisc(url: URL(fileURLWithPath: "/tmp/myos.iso"), info: makeDisc(bootable: true, label: "MYOS"))
        XCTAssertEqual(draft.bootSource, .image, "the program the user imported keeps its place")

        // The media page's disc row sets this directly.
        draft.bootSource = .disc
        XCTAssertTrue(draft.canContinue(from: .third))
        XCTAssertTrue(draft.canCreate)
        XCTAssertEqual(draft.makeSpec().bootSource, .disc)
    }

    func testDetachingTheBootDiscFallsBackToProgramOrFirmware() {
        var draft = CreateDraft()
        draft.chooseMode(.emulate)
        draft.choosePath(.customProgram)
        draft.attachDisc(url: URL(fileURLWithPath: "/tmp/myos.iso"), info: makeDisc(bootable: true, label: "MYOS"))
        XCTAssertEqual(draft.bootSource, .disc)
        draft.detachDisc()
        XCTAssertEqual(draft.bootSource, .demo)

        draft.attachProgram(url: URL(fileURLWithPath: "/tmp/kernel.bin"))
        draft.attachDisc(url: URL(fileURLWithPath: "/tmp/myos.iso"), info: makeDisc(bootable: true, label: "MYOS"))
        draft.bootSource = .disc
        draft.detachDisc()
        XCTAssertEqual(draft.bootSource, .image)
    }

    func testClearingTheProgramFallsBackToTheBootableDisc() {
        var draft = CreateDraft()
        draft.chooseMode(.emulate)
        draft.choosePath(.customProgram)
        draft.attachProgram(url: URL(fileURLWithPath: "/tmp/kernel.bin"))
        draft.attachDisc(url: URL(fileURLWithPath: "/tmp/myos.iso"), info: makeDisc(bootable: true, label: "MYOS"))
        XCTAssertEqual(draft.bootSource, .image)
        draft.clearProgram()
        XCTAssertEqual(draft.bootSource, .disc, "with no program left, the bootable disc is the medium")
    }

    func testAForeignDiscOnTheCustomProgramPathIsTheMediumAndExplained() {
        var draft = CreateDraft()
        draft.chooseMode(.emulate)
        draft.choosePath(.customProgram)
        var info = makeDisc(bootable: true, label: "WINDOWS 11")
        info.bootArchitecture = .x86_64
        info.bootImageKind = .otherELF
        draft.attachDisc(url: URL(fileURLWithPath: "/tmp/win.iso"), info: info)

        XCTAssertEqual(draft.bootSource, .disc, "the ISO is what the user gave, so it is what the machine would try")
        XCTAssertFalse(info.bootsOnThisEngine)
        XCTAssertTrue(draft.warnings.contains { $0.contains("x86") }, "the review must say why: \(draft.warnings)")
    }

    func testSwitchingBackToTheFirmwareKeepsABootableDiscAsReadableMedia() {
        var draft = CreateDraft()
        draft.chooseMode(.emulate)
        draft.choosePath(.customProgram)
        draft.attachDisc(url: URL(fileURLWithPath: "/tmp/myos.iso"), info: makeDisc(bootable: true, label: "MYOS"))
        draft.bootSource = .demo

        XCTAssertTrue(draft.canContinue(from: .third))
        XCTAssertEqual(draft.makeSpec().bootSource, .demo)
        XCTAssertTrue(draft.summaryRows.contains { $0.label == "Disc" })
        XCTAssertFalse(draft.warnings.contains { $0.contains("x86") })
    }

    func testAnUnloadableDiscOnTheCustomProgramPathLeavesTheFirmware() {
        var draft = CreateDraft()
        draft.chooseMode(.emulate)
        draft.choosePath(.customProgram)
        draft.attachDisc(url: URL(fileURLWithPath: "/tmp/data.iso"), info: makeDisc(bootable: false, label: "DATA"))
        XCTAssertEqual(draft.bootSource, .demo)
        XCTAssertTrue(draft.canContinue(from: .third))
    }

    // MARK: - Teleoperate rules

    func testTeleoperateNeedsAHost() {
        var draft = CreateDraft()
        draft.chooseMode(.teleoperate)
        XCTAssertEqual(draft.mode, .teleoperate)
        XCTAssertFalse(draft.canContinue(from: .second))
        XCTAssertFalse(draft.canCreate)

        draft.remote.host = "mac-mini.local"
        XCTAssertTrue(draft.canContinue(from: .second))
        XCTAssertTrue(draft.canContinue(from: .third), "the password is optional")
        XCTAssertTrue(draft.canCreate)
    }

    func testTeleoperateRejectsAnImpossiblePort() {
        var draft = CreateDraft()
        draft.chooseMode(.teleoperate)
        draft.remote.host = "10.0.0.4"
        draft.remote.port = 0
        XCTAssertFalse(draft.canContinue(from: .second))
        draft.remote.port = 5900
        XCTAssertTrue(draft.canContinue(from: .second))
    }

    func testTeleoperateSpecCarriesNoPasswordAndNoJIT() {
        var draft = CreateDraft()
        draft.chooseMode(.teleoperate)
        draft.remote.host = "10.0.0.4"
        draft.remote.port = 5901
        draft.remotePassword = "hunter2"
        draft.name = "Desk"

        let spec = draft.makeSpec()
        XCTAssertEqual(spec.mode, .teleoperate)
        XCTAssertEqual(spec.remote?.host, "10.0.0.4")
        XCTAssertEqual(spec.remote?.port, 5901)
        XCTAssertFalse(spec.wantsJIT, "there is no local engine to translate")
        XCTAssertEqual(spec.remote?.viewOnly, false)

        let data = try? JSONEncoder().encode(spec)
        let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        XCTAssertFalse(text.contains("hunter2"), "a password must never be written into the record")
    }

    func testTeleoperateWarnsAboutLoopback() {
        var draft = CreateDraft()
        draft.chooseMode(.teleoperate)
        draft.remote.host = "localhost"
        XCTAssertTrue(draft.warnings.contains { $0.contains("this phone") })
    }

    func testReviewSummaryNamesTheRemoteAddress() {
        var draft = CreateDraft()
        draft.chooseMode(.teleoperate)
        draft.remote.host = "desk.lan"
        draft.remote.port = 5902
        let values = draft.summaryRows.map { $0.value }
        XCTAssertTrue(values.contains("desk.lan:5902"))
        XCTAssertTrue(values.contains("RFB (VNC)"))
    }

    // MARK: - Address parsing

    func testAddressParsingAcceptsWhatPeoplePaste() {
        XCTAssertEqual(RemoteConfiguration.parse("mac.local").host, "mac.local")
        XCTAssertNil(RemoteConfiguration.parse("mac.local").port)
        XCTAssertEqual(RemoteConfiguration.parse("mac.local:5901").port, 5901)
        XCTAssertEqual(RemoteConfiguration.parse("vnc://mac.local:5901/").host, "mac.local")
        XCTAssertEqual(RemoteConfiguration.parse("vnc://mac.local:5901/").port, 5901)
        XCTAssertEqual(RemoteConfiguration.parse("[::1]:5900").host, "::1")
        XCTAssertEqual(RemoteConfiguration.parse("[::1]:5900").port, 5900)
        XCTAssertEqual(RemoteConfiguration.parse("[fe80::1]").host, "fe80::1")
    }

    func testNormalizeSplitsAHostAndPort() {
        var configuration = RemoteConfiguration()
        configuration.host = " vnc://desk.local:5902/ "
        configuration.normalize()
        XCTAssertEqual(configuration.host, "desk.local")
        XCTAssertEqual(configuration.port, 5902)
        XCTAssertEqual(configuration.displayName, "desk.local:5902")
    }

    func testNormalizeRepairsAnImpossiblePort() {
        var configuration = RemoteConfiguration(host: "desk.local", port: 90000, viewOnly: false, scaling: .fit)
        configuration.normalize()
        XCTAssertEqual(configuration.port, 5900)
        XCTAssertTrue(configuration.isValid)
    }

    func testEmptyAddressIsInvalid() {
        var configuration = RemoteConfiguration()
        configuration.host = "   "
        XCTAssertFalse(configuration.isValid)
        XCTAssertNotNil(configuration.validationMessage)
    }

    // MARK: - Disc diagnosis

    func testWindowsMediaIsIdentifiedAndCalledOut() {
        let info = makeDisc(
            bootable: true,
            label: "CCCOMA_X64FRE_EN-GB_DV9",
            files: [
                DiscFile(path: "bootmgr", size: 400_000),
                DiscFile(path: "sources/install.wim", size: 4_000_000_000),
                DiscFile(path: "setup.exe", size: 100_000),
            ]
        )
        XCTAssertEqual(info.guestMedia, .windows)
        XCTAssertTrue(info.isForeignToThisEngine)
        XCTAssertTrue(info.compatibilityNote.contains("cannot boot here"), info.compatibilityNote)
        XCTAssertTrue(info.compatibilityNote.contains("Teleoperate"), "the honest alternative is named")
    }

    func testLinuxMediaIsIdentified() {
        let info = makeDisc(
            bootable: true,
            label: "Ubuntu 24.04 LTS amd64",
            files: [
                DiscFile(path: "casper/vmlinuz", size: 11_000_000),
                DiscFile(path: "isolinux/isolinux.bin", size: 40_000),
            ]
        )
        XCTAssertEqual(info.guestMedia, .linux)
        XCTAssertTrue(info.isForeignToThisEngine)
    }

    func testARiscvLabelWithoutAnElfIsCautious() {
        // A distro ISO can carry "riscv" in its label and still be RV64 with a
        // supervisor-mode kernel. That is not this engine, and the note says
        // so instead of promising a boot.
        let info = makeDisc(bootable: true, label: "riscv64 linux 6.1", files: [])
        XCTAssertEqual(info.guestMedia, .riscv32)
        XCTAssertTrue(info.compatibilityNote.contains("64-bit"), info.compatibilityNote)
        XCTAssertTrue(info.compatibilityNote.contains("RV32IMA"), info.compatibilityNote)
    }

    func testARV32ElfOutranksPCFileNames() {
        var info = makeDisc(
            bootable: true,
            label: "GRUB",
            files: [DiscFile(path: "EFI/boot/bootx64.efi", size: 1000)]
        )
        info.bootImageKind = .elf32RISCVCandidate
        XCTAssertEqual(info.guestMedia, .riscv32)
        XCTAssertFalse(info.isForeignToThisEngine)
        XCTAssertTrue(info.compatibilityNote.contains("RISC-V"))
    }

    func testUnknownMediaIsAttemptedNotRejected() {
        let info = makeDisc(bootable: true, label: "IVM TEST ISO", files: [])
        XCTAssertEqual(info.guestMedia, .unknown)
        XCTAssertFalse(info.isForeignToThisEngine)
        XCTAssertTrue(info.compatibilityNote.contains("30 seconds"))
    }

    // MARK: - Helpers

    private func makeDisc(
        bootable: Bool = false,
        label: String = "TEST",
        files: [DiscFile] = []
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
            preferredBootIndex: 0,
            bootImageBytes: bootable ? 2048 : nil
        )
    }
}
