import XCTest

@testable import iVM

/// The x86 engine test now gets drives. These tests cover the two halves that
/// can run without QEMU: the command line it is handed, and the media folder
/// the screen manages.
final class QEMUSpikeMediaTests: XCTestCase {
    private var root: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var temporaryFolders: [URL] = []

    override func setUpWithError() throws {
        suiteName = "QEMUSpikeMediaTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("qemu-media-tests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        for folder in temporaryFolders {
            try? FileManager.default.removeItem(at: folder)
        }
        temporaryFolders = []
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func makeMedia(
        available: Int64? = 64 * 1024 * 1024 * 1024,
        varsTemplate: URL? = nil
    ) -> QEMUSpikeMedia {
        QEMUSpikeMedia(
            directory: root.appendingPathComponent("qemu-spike", isDirectory: true),
            defaults: defaults,
            availableCapacity: { _ in available },
            varsTemplate: varsTemplate ?? root.appendingPathComponent("bundle/edk2-i386-vars.fd")
        )
    }

    /// A picked file in its own throwaway folder, keeping the name the user
    /// would see. The file sits under the temporary directory, like the copy
    /// the document picker hands over.
    private func temporaryFile(named name: String, bytes: Data) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("qemu-media-source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        temporaryFolders.append(folder)
        let url = folder.appendingPathComponent(name)
        try bytes.write(to: url)
        return url
    }

    // MARK: - QEMU arguments

    func testArgumentsWithNoMediaKeepTheBareQ35Machine() {
        let directory = URL(fileURLWithPath: "/tmp/qemu firmware")
        let arguments = QEMUEngine.arguments(
            qemuDirectory: directory,
            isoPath: nil,
            diskPath: nil,
            vncDisplay: 1,
            serialPath: "/tmp/qemu-serial.log"
        )
        XCTAssertEqual(arguments, [
            "qemu-system-x86_64",
            "-L", directory.path,
            "-name", "iVM x86 engine spike",
            "-machine", "q35",
            "-accel", "tcg",
            "-cpu", "max",
            "-smp", "1",
            "-m", "512",
            "-display", "none",
            "-vnc", "127.0.0.1:1",
            "-boot", "menu=on",
            "-serial", "file:/tmp/qemu-serial.log",
        ])
    }

    func testAnISOIsAReadOnlyIDECDThatBootsFirst() {
        let arguments = QEMUEngine.arguments(
            qemuDirectory: URL(fileURLWithPath: "/fw"),
            isoPath: "/media/installer.iso",
            diskPath: nil,
            vncDisplay: 1,
            serialPath: "/tmp/s.log"
        )
        XCTAssertTrue(arguments.contains("ide-cd,bus=ide.0,drive=driveCD"))
        XCTAssertTrue(arguments.contains("file=/media/installer.iso,if=none,id=driveCD,media=cdrom,format=raw,readonly=on"))
        XCTAssertFalse(arguments.contains { $0.contains("ide-hd") || $0.contains("driveDisk") })
        XCTAssertEqual(value(after: "-boot", in: arguments), "once=d,menu=on")
    }

    func testADiskIsAWritableIDEHardDiskOnTheSecondBus() {
        let arguments = QEMUEngine.arguments(
            qemuDirectory: URL(fileURLWithPath: "/fw"),
            isoPath: nil,
            diskPath: "/media/disk.img",
            vncDisplay: 1,
            serialPath: "/tmp/s.log"
        )
        XCTAssertTrue(arguments.contains("ide-hd,bus=ide.1,drive=driveDisk"))
        XCTAssertTrue(arguments.contains("file=/media/disk.img,if=none,id=driveDisk,media=disk,format=raw"))
        XCTAssertFalse(arguments.contains { $0.contains("ide-cd") || $0.contains("driveCD") })
        XCTAssertFalse(arguments.contains { $0.contains("readonly=on") }, "the disk must stay writable")
        XCTAssertEqual(value(after: "-boot", in: arguments), "menu=on", "with no ISO the default order tries the disk first")
    }

    func testBothMediaShareTheTwoIDEBusesAndTheCDBootsFirst() {
        let arguments = QEMUEngine.arguments(
            qemuDirectory: URL(fileURLWithPath: "/fw"),
            isoPath: "/media/installer.iso",
            diskPath: "/media/disk.img",
            vncDisplay: 1,
            serialPath: "/tmp/s.log"
        )
        XCTAssertTrue(arguments.contains("ide-cd,bus=ide.0,drive=driveCD"))
        XCTAssertTrue(arguments.contains("ide-hd,bus=ide.1,drive=driveDisk"))
        XCTAssertEqual(value(after: "-boot", in: arguments), "once=d,menu=on")
    }

    func testEveryDeviceNamesADriveBackendThatExists() {
        let arguments = QEMUEngine.arguments(
            qemuDirectory: URL(fileURLWithPath: "/fw"),
            isoPath: "/media/installer.iso",
            diskPath: "/media/disk.img",
            vncDisplay: 1,
            serialPath: "/tmp/s.log"
        )
        let devices = values(after: "-device", in: arguments)
        let drives = values(after: "-drive", in: arguments)
        XCTAssertEqual(devices.count, 2)
        for device in devices {
            guard let range = device.range(of: "drive=") else {
                XCTFail("device without a drive: \(device)")
                continue
            }
            let id = device[range.upperBound...].split(separator: ",").first.map(String.init) ?? ""
            XCTAssertTrue(drives.contains { $0.contains("id=\(id),") }, "no backend for \(device)")
        }
    }

    func testUEFIPutsEdk2CodeAndTheSettingsFileOnPflash() {
        let arguments = QEMUEngine.arguments(
            qemuDirectory: URL(fileURLWithPath: "/fw"),
            isoPath: "/media/installer.iso",
            diskPath: "/media/disk.img",
            firmware: .uefi,
            uefiVarsPath: "/media/efivars.fd",
            vncDisplay: 1,
            serialPath: "/tmp/s.log"
        )
        XCTAssertTrue(arguments.contains("if=pflash,format=raw,unit=0,file=/fw/edk2-x86_64-code.fd,readonly=on"))
        XCTAssertTrue(arguments.contains("if=pflash,format=raw,unit=1,file=/media/efivars.fd"))
        XCTAssertEqual(value(after: "-boot", in: arguments), "once=d,menu=on", "UEFI keeps the CD-first boot order")
        let pflash = arguments.filter { $0.contains("if=pflash") }
        XCTAssertEqual(pflash.count, 2)
        XCTAssertTrue(pflash[0].contains("readonly=on"), "the edk2 code image must stay read-only")
        XCTAssertFalse(pflash[1].contains("readonly=on"), "the settings file must stay writable")
    }

    func testBIOSFirmwareNeverAddsPflashDrives() {
        let arguments = QEMUEngine.arguments(
            qemuDirectory: URL(fileURLWithPath: "/fw"),
            isoPath: "/media/installer.iso",
            diskPath: "/media/disk.img",
            firmware: .bios,
            uefiVarsPath: "/media/efivars.fd",
            vncDisplay: 1,
            serialPath: "/tmp/s.log"
        )
        XCTAssertFalse(arguments.contains { $0.contains("pflash") }, "SeaBIOS must ignore the UEFI settings file")
        XCTAssertFalse(arguments.contains { $0.contains("edk2") })
    }

    func testUEFIAddsDrivesWithoutExtraDevices() {
        let arguments = QEMUEngine.arguments(
            qemuDirectory: URL(fileURLWithPath: "/fw"),
            isoPath: "/media/installer.iso",
            diskPath: "/media/disk.img",
            firmware: .uefi,
            uefiVarsPath: "/media/efivars.fd",
            vncDisplay: 1,
            serialPath: "/tmp/s.log"
        )
        XCTAssertEqual(values(after: "-device", in: arguments).count, 2, "pflash is a drive on the board, not a -device")
        XCTAssertEqual(values(after: "-drive", in: arguments).count, 4, "two pflash chips plus the CD and the disk")
    }

    // MARK: - The ISO

    func testImportingAnISOFromThePickersTemporaryCopyMovesItIntoPlace() async throws {
        let media = makeMedia()
        let bytes = Data((0..<4096).map { UInt8($0 % 251) })
        let source = try temporaryFile(named: "My Installer.iso", bytes: bytes)
        defer { try? FileManager.default.removeItem(at: source) }

        let imported = await media.importISO(from: source)

        XCTAssertTrue(imported)
        XCTAssertNil(media.errorMessage)
        XCTAssertTrue(media.hasISO)
        XCTAssertEqual(media.isoDisplayName, source.lastPathComponent)
        XCTAssertEqual(media.isoBytes, Int64(bytes.count))
        XCTAssertEqual(media.attachedISOURL, media.isoURL)
        XCTAssertEqual(try Data(contentsOf: media.isoURL), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path), "the picker's tmp copy is moved, not left behind")
        XCTAssertEqual(media.isoURL.lastPathComponent, "installer.iso")
        XCTAssertFalse(media.isoURL.path.contains(","), "QEMU's -drive file= cannot carry a comma")
    }

    func testAnEmptyFileIsRefused() async throws {
        let media = makeMedia()
        let source = try temporaryFile(named: "empty.iso", bytes: Data())
        defer { try? FileManager.default.removeItem(at: source) }

        let imported = await media.importISO(from: source)

        XCTAssertFalse(imported)
        XCTAssertFalse(media.hasISO)
        XCTAssertNil(media.attachedISOURL)
        XCTAssertEqual(media.errorMessage, DiscImportError.empty.errorDescription)
    }

    func testAnImageOverTheLimitIsRefusedBeforeItIsCopied() throws {
        let source = try temporaryFile(named: "big.iso", bytes: Data(repeating: 1, count: 11))
        defer { try? FileManager.default.removeItem(at: source) }
        let destination = root.appendingPathComponent("qemu-spike/installer.iso")

        XCTAssertThrowsError(
            try QEMUSpikeMedia.copyISO(
                from: source,
                to: destination,
                maximumBytes: 10,
                availableCapacity: nil
            )
        ) { error in
            guard case DiscImportError.tooLarge = error else {
                return XCTFail("expected tooLarge, got \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "a refused file is left where it was")
    }

    func testAnImageThatDoesNotFitInFreeSpaceIsRefused() throws {
        let source = try temporaryFile(named: "iso", bytes: Data(repeating: 7, count: 20))
        defer { try? FileManager.default.removeItem(at: source) }
        let destination = root.appendingPathComponent("qemu-spike/installer.iso")

        XCTAssertThrowsError(
            try QEMUSpikeMedia.copyISO(
                from: source,
                to: destination,
                maximumBytes: 100,
                availableCapacity: 12
            )
        ) { error in
            guard case QEMUSpikeMedia.MediaError.noSpace(let needed, let available) = error else {
                return XCTFail("expected noSpace, got \(error)")
            }
            XCTAssertEqual(needed, 20)
            XCTAssertEqual(available, 12)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testImportingAnotherISOReplacesTheFirstAndRefreshesState() async throws {
        let media = makeMedia()
        let first = try temporaryFile(named: "first.iso", bytes: Data(repeating: 1, count: 16))
        let second = try temporaryFile(named: "second.iso", bytes: Data(repeating: 2, count: 32))
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }

        let importedFirst = await media.importISO(from: first)
        XCTAssertTrue(importedFirst)
        let importedSecond = await media.importISO(from: second)
        XCTAssertTrue(importedSecond)

        XCTAssertEqual(media.isoDisplayName, second.lastPathComponent)
        XCTAssertEqual(media.isoBytes, 32)
        XCTAssertEqual(try Data(contentsOf: media.isoURL), Data(repeating: 2, count: 32))
    }

    func testRemovingTheISOClearsTheAttachment() async throws {
        let media = makeMedia()
        let source = try temporaryFile(named: "installer.iso", bytes: Data(repeating: 3, count: 16))
        defer { try? FileManager.default.removeItem(at: source) }
        let imported = await media.importISO(from: source)
        XCTAssertTrue(imported)

        media.removeISO()

        XCTAssertFalse(media.hasISO)
        XCTAssertNil(media.attachedISOURL)
        XCTAssertNil(media.isoName)
        XCTAssertEqual(media.isoDisplayName, "Installer ISO")
        XCTAssertEqual(media.isoBytes, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: media.isoURL.path))
    }

    // MARK: - The virtual disk

    func testDiskSizeChoicesAreTheAdvertisedSizes() {
        XCTAssertEqual(QEMUSpikeMedia.DiskSize.allCases.map(\.label), ["512 MB", "2 GB", "4 GB"])
        XCTAssertEqual(QEMUSpikeMedia.DiskSize.mb512.rawValue, 512 * 1024 * 1024)
        XCTAssertEqual(QEMUSpikeMedia.DiskSize.gb2.rawValue, 2 * 1024 * 1024 * 1024)
        XCTAssertEqual(QEMUSpikeMedia.DiskSize.gb4.rawValue, 4 * 1024 * 1024 * 1024)
    }

    func testANewDiskIsSparseAndHasTheChosenSize() throws {
        let media = makeMedia()
        let bytes: Int64 = 64 * 1024 * 1024

        XCTAssertTrue(media.createDisk(bytes: bytes))

        XCTAssertTrue(media.hasDisk)
        XCTAssertEqual(media.diskBytes, bytes)
        XCTAssertEqual(media.attachedDiskURL, media.diskURL)
        XCTAssertEqual(media.diskURL.lastPathComponent, "disk.img")
        XCTAssertFalse(media.diskURL.path.contains(","), "QEMU's -drive file= cannot carry a comma")
        let values = try media.diskURL.resourceValues(forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey])
        XCTAssertEqual(Int64(values.fileSize ?? 0), bytes)
        let allocated = Int64(values.totalFileAllocatedSize ?? Int(values.fileSize ?? 0))
        XCTAssertLessThan(allocated, bytes / 4, "a sparse disk must not use its full size before the guest writes")
    }

    func testReplacingADiskErasesItsContents() throws {
        let media = makeMedia()
        XCTAssertTrue(media.createDisk(bytes: 4096))
        let handle = try FileHandle(forWritingTo: media.diskURL)
        try handle.write(contentsOf: Data([0xAA, 0xBB, 0xCC, 0xDD]))
        try handle.close()

        XCTAssertTrue(media.createDisk(bytes: 8192))

        XCTAssertEqual(media.diskBytes, 8192)
        let data = try Data(contentsOf: media.diskURL)
        XCTAssertEqual(data.count, 8192)
        XCTAssertEqual(data.prefix(4), Data(repeating: 0, count: 4))
    }

    func testCreatingADiskThatDoesNotFitInFreeSpaceIsRefused() {
        let media = makeMedia(available: 1024)

        let created = media.createDisk(bytes: 2048)

        XCTAssertFalse(created)
        XCTAssertFalse(media.hasDisk)
        XCTAssertFalse(FileManager.default.fileExists(atPath: media.diskURL.path))
        XCTAssertNotNil(media.errorMessage)
    }

    func testRemovingTheDiskLeavesNothingAttached() {
        let media = makeMedia()
        XCTAssertTrue(media.createDisk(bytes: 4096))

        media.removeDisk()

        XCTAssertFalse(media.hasDisk)
        XCTAssertNil(media.attachedDiskURL)
        XCTAssertEqual(media.diskBytes, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: media.diskURL.path))
    }

    // MARK: - Firmware and the UEFI settings file

    func testFirmwareChoicesHaveDistinctNames() {
        XCTAssertEqual(QEMUFirmware.allCases, [.uefi, .bios])
        XCTAssertEqual(QEMUFirmware.uefi.label, "UEFI (EDK2)")
        XCTAssertEqual(QEMUFirmware.bios.label, "BIOS (SeaBIOS)")
        XCTAssertNotEqual(QEMUFirmware.uefi.detail, QEMUFirmware.bios.detail)
    }

    func testFirmwareDefaultsToUEFIAndIsRememberedAcrossVisits() {
        let first = makeMedia()
        XCTAssertEqual(first.firmware, .uefi)

        first.firmware = .bios

        let reopened = makeMedia()
        XCTAssertEqual(reopened.firmware, .bios, "the Boot media picker must reopen on the chosen firmware")
    }

    func testFirstUEFIStartCopiesTheSettingsTemplate() throws {
        let template = try temporaryFile(named: "edk2-i386-vars.fd", bytes: Data(repeating: 0x5A, count: 528))
        let media = makeMedia(varsTemplate: template)

        XCTAssertFalse(media.hasVarsStore)
        XCTAssertTrue(media.prepareVarsStore())

        XCTAssertTrue(media.hasVarsStore)
        XCTAssertNil(media.errorMessage)
        XCTAssertEqual(media.varsURL.lastPathComponent, "efivars.fd")
        XCTAssertFalse(media.varsURL.path.contains(","), "QEMU's -drive file= cannot carry a comma")
        XCTAssertEqual(try Data(contentsOf: media.varsURL), Data(repeating: 0x5A, count: 528))
        XCTAssertTrue(FileManager.default.fileExists(atPath: template.path), "the template stays where it was")
    }

    func testAnExistingSettingsFileIsKeptWithItsBootEntries() throws {
        let template = try temporaryFile(named: "edk2-i386-vars.fd", bytes: Data(repeating: 0x11, count: 16))
        let media = makeMedia(varsTemplate: template)
        XCTAssertTrue(media.prepareVarsStore())
        let edited = Data([1, 2, 3, 4])
        try edited.write(to: media.varsURL)

        XCTAssertTrue(media.prepareVarsStore())

        XCTAssertEqual(try Data(contentsOf: media.varsURL), edited, "a later start must not overwrite what UEFI wrote")
    }

    func testAnEmptySettingsFileIsFilledFromTheTemplate() throws {
        let template = try temporaryFile(named: "edk2-i386-vars.fd", bytes: Data(repeating: 0x22, count: 8))
        let media = makeMedia(varsTemplate: template)
        try FileManager.default.createDirectory(at: media.directory, withIntermediateDirectories: true)
        try Data().write(to: media.varsURL)
        XCTAssertFalse(media.hasVarsStore, "a zero-byte file is not a usable settings store")

        XCTAssertTrue(media.prepareVarsStore())

        XCTAssertEqual(try Data(contentsOf: media.varsURL), Data(repeating: 0x22, count: 8))
    }

    func testAMissingTemplateIsAnErrorAndLeavesNoSettingsFile() {
        let media = makeMedia()

        XCTAssertFalse(media.prepareVarsStore())

        XCTAssertFalse(media.hasVarsStore)
        XCTAssertFalse(FileManager.default.fileExists(atPath: media.varsURL.path))
        XCTAssertEqual(
            media.errorMessage,
            QEMUSpikeMedia.MediaError.firmwareStoreFailed("edk2-i386-vars.fd is not in this build").errorDescription
        )
    }

    func testANewDiskAlsoResetsTheSettingsFile() throws {
        let template = try temporaryFile(named: "edk2-i386-vars.fd", bytes: Data(repeating: 0x33, count: 16))
        let media = makeMedia(varsTemplate: template)
        XCTAssertTrue(media.createDisk(bytes: 4096))
        XCTAssertTrue(media.prepareVarsStore())
        XCTAssertTrue(media.hasVarsStore)

        XCTAssertTrue(media.createDisk(bytes: 8192))

        XCTAssertFalse(media.hasVarsStore, "a fresh disk must not inherit the old system's UEFI boot entries")
        XCTAssertFalse(FileManager.default.fileExists(atPath: media.varsURL.path))
    }

    func testRemovingTheDiskAlsoResetsTheSettingsFile() throws {
        let template = try temporaryFile(named: "edk2-i386-vars.fd", bytes: Data(repeating: 0x44, count: 16))
        let media = makeMedia(varsTemplate: template)
        XCTAssertTrue(media.createDisk(bytes: 4096))
        XCTAssertTrue(media.prepareVarsStore())

        media.removeDisk()

        XCTAssertFalse(media.hasVarsStore)
        XCTAssertFalse(FileManager.default.fileExists(atPath: media.varsURL.path))
    }

    // MARK: - Across visits

    func testMediaAreReadBackFromTheFolderWhenTheScreenReopens() async throws {
        let first = makeMedia()
        let source = try temporaryFile(named: "Windows XP.iso", bytes: Data(repeating: 5, count: 64))
        defer { try? FileManager.default.removeItem(at: source) }
        let imported = await first.importISO(from: source)
        XCTAssertTrue(imported)
        XCTAssertTrue(first.createDisk(bytes: 4096))
        XCTAssertTrue(first.summary.hasPrefix("CD Windows XP.iso"), first.summary)
        XCTAssertTrue(first.summary.contains("disk"), first.summary)

        let reopened = makeMedia()

        XCTAssertTrue(reopened.hasISO)
        XCTAssertTrue(reopened.hasDisk)
        XCTAssertEqual(reopened.isoDisplayName, "Windows XP.iso")
        XCTAssertEqual(reopened.isoBytes, 64)
        XCTAssertEqual(reopened.diskBytes, 4096)
        XCTAssertEqual(reopened.attachedISOURL, first.isoURL)
        XCTAssertEqual(reopened.attachedDiskURL, first.diskURL)
    }

    func testAnEmptyFolderReportsNoMedia() {
        let media = makeMedia()
        XCTAssertFalse(media.hasISO)
        XCTAssertFalse(media.hasDisk)
        XCTAssertNil(media.attachedISOURL)
        XCTAssertNil(media.attachedDiskURL)
        XCTAssertEqual(media.summary, "No media attached · UEFI (EDK2)")
    }

    /// The free-space query must work on the first visit, before the media
    /// folder exists: it falls back to the nearest existing folder.
    func testVolumeCapacityIsReadForAFolderThatDoesNotExistYet() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let missing = root.appendingPathComponent("qemu-spike", isDirectory: true)

        let capacity = QEMUSpikeMedia.volumeCapacity(at: missing)

        XCTAssertNotNil(capacity)
        XCTAssertGreaterThan(capacity ?? 0, 0)
    }

    func testInitCreatesTheMediaFolderSoFreeSpaceCanBeRead() {
        let directory = root.appendingPathComponent("qemu-spike", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))

        let media = makeMedia()

        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: media.directory.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
        XCTAssertNotNil(QEMUSpikeMedia.volumeCapacity(at: media.directory))
    }

    // MARK: - Helpers

    private func value(after flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else {
            return nil
        }
        return arguments[index + 1]
    }

    private func values(after flag: String, in arguments: [String]) -> [String] {
        arguments.indices.compactMap { index in
            arguments[index] == flag && arguments.indices.contains(index + 1) ? arguments[index + 1] : nil
        }
    }
}
