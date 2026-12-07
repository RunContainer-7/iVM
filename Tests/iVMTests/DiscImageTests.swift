import XCTest

@testable import iVM

/// The disc parser is fed hand-built images rather than fixture files: the
/// layout is the thing under test, and writing it byte by byte in the test
/// keeps every offset visible.
final class DiscImageTests: XCTestCase {

    // MARK: - Fixture

    /// A 24-sector ISO 9660 image with one file and an El Torito catalog.
    ///
    /// Optionally the boot image at LBA 20 is filled with RV32 words, which is
    /// how the boot tests get a disc that this CPU can actually execute.
    ///
    ///     16  primary volume descriptor
    ///     17  El Torito boot record  → catalog at 19
    ///     18  root directory         → HELLO.TXT at 20
    ///     19  boot catalog
    private func makeISO(
        bootProgram: [UInt32] = [],
        bootLBA: UInt32 = 20,
        bootData: Data? = nil,
        sectorCount: UInt16? = nil,
        sectionEntry: Bool = false,
        defaultBootable: Bool = false,
        sectionBootData: Data? = nil,
        sectionLBA: UInt32 = 21,
        rootFileName: String? = nil
    ) -> Data {
        let sector = 2048
        var bytes = [UInt8](repeating: 0, count: 24 * sector)

        func put32(_ value: UInt32, at offset: Int) {
            bytes[offset] = UInt8(truncatingIfNeeded: value)
            bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
            bytes[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
            bytes[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
        }

        func put16(_ value: UInt16, at offset: Int) {
            bytes[offset] = UInt8(truncatingIfNeeded: value)
            bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
        }

        func putString(_ text: String, at offset: Int) {
            for (index, byte) in text.utf8.enumerated() {
                bytes[offset + index] = byte
            }
        }

        /// A directory record. Its length must be even, which is why the pad
        /// depends on the combined size rather than on the name alone.
        func writeRecord(at offset: Int, extent: UInt32, size: UInt32, flags: UInt8, name: [UInt8]) {
            let unpadded = 33 + name.count
            let length = unpadded + (unpadded % 2)
            bytes[offset] = UInt8(length)
            put32(extent, at: offset + 2)
            put32(size, at: offset + 10)
            bytes[offset + 25] = flags
            put16(1, at: offset + 28)
            bytes[offset + 32] = UInt8(name.count)
            for (index, byte) in name.enumerated() {
                bytes[offset + 33 + index] = byte
            }
        }

        // Primary Volume Descriptor.
        let pvd = 16 * sector
        bytes[pvd] = 0x01
        putString("CD001", at: pvd + 1)
        bytes[pvd + 6] = 0x01
        putString("IVM TEST ISO", at: pvd + 40)
        for index in 13..<32 {
            bytes[pvd + 40 + index] = 0x20 // space-padded, as the spec requires
        }
        put32(24, at: pvd + 80)
        put32(24, at: pvd + 84) // big-endian mirror
        writeRecord(at: pvd + 156, extent: 18, size: UInt32(sector), flags: 0x02, name: [0x00])

        // El Torito boot record, pointing at catalog sector 19.
        let boot = 17 * sector
        bytes[boot] = 0x00
        putString("CD001", at: boot + 1)
        bytes[boot + 6] = 0x01
        putString("EL TORITO SPECIFICATION", at: boot + 7)
        put32(19, at: boot + 71)

        // Root directory.
        let root = 18 * sector
        writeRecord(at: root, extent: 18, size: UInt32(sector), flags: 0x02, name: [0x00])
        writeRecord(at: root + 34, extent: 18, size: UInt32(sector), flags: 0x02, name: [0x01])
        writeRecord(at: root + 68, extent: 20, size: 5, flags: 0x00, name: Array("HELLO.TXT;1".utf8))
        if let rootFileName = rootFileName {
            writeRecord(at: root + 112, extent: 22, size: 1, flags: 0x00, name: Array(rootFileName.utf8))
        }

        // The boot image: words, or a real file (an ELF, for the boot test).
        let imageStart = Int(bootLBA) * sector
        var imageBytes: [UInt8] = []
        if let bootData = bootData {
            imageBytes = [UInt8](bootData)
        } else {
            for word in bootProgram {
                imageBytes.append(UInt8(truncatingIfNeeded: word))
                imageBytes.append(UInt8(truncatingIfNeeded: word >> 8))
                imageBytes.append(UInt8(truncatingIfNeeded: word >> 16))
                imageBytes.append(UInt8(truncatingIfNeeded: word >> 24))
            }
        }
        let bootBytes = imageBytes.isEmpty ? 2048 : imageBytes.count
        let sectors = sectorCount ?? UInt16((bootBytes + 511) / 512)
        if imageStart >= 0, imageStart + imageBytes.count <= bytes.count {
            bytes.replaceSubrange(imageStart..<(imageStart + imageBytes.count), with: imageBytes)
        }
        if let sectionBootData = sectionBootData {
            let sectionStart = Int(sectionLBA) * sector
            let sectionBytes = [UInt8](sectionBootData)
            if sectionStart >= 0, sectionStart + sectionBytes.count <= bytes.count {
                bytes.replaceSubrange(sectionStart..<(sectionStart + sectionBytes.count), with: sectionBytes)
            }
        }

        // Boot catalog: a 32-byte validation entry, then the initial entry.
        // There is no count field — a parser that reads one is reading the
        // first entry's boot indicator instead.
        let catalog = 19 * sector
        bytes[catalog] = 0x01
        bytes[catalog + 1] = 0x00 // x86
        bytes[catalog + 30] = 0x55
        bytes[catalog + 31] = 0xAA

        func writeEntry(at base: Int, bootable: Bool, sectors: UInt16, lba: UInt32) {
            bytes[base] = bootable ? 0x88 : 0x00
            bytes[base + 1] = 0x00 // no emulation
            put16(0x7C0, at: base + 2)
            put16(sectors, at: base + 6)
            put32(lba, at: base + 8)
        }

        if sectionEntry {
            // A default entry (bootable or not), then one final section header
            // with one bootable entry whose platform comes from that header.
            writeEntry(
                at: catalog + 32,
                bootable: defaultBootable,
                sectors: defaultBootable ? sectors : 0,
                lba: defaultBootable ? bootLBA : 0
            )
            bytes[catalog + 64] = 0x91 // final section header
            bytes[catalog + 65] = 0x01 // PowerPC, to prove per-section platform
            put16(1, at: catalog + 66)
            putString("RISC-V", at: catalog + 68)
            let sectionSectors = sectionBootData.map { UInt16(($0.count + 511) / 512) } ?? sectors
            let sectionEntryLBA = sectionBootData == nil ? bootLBA : sectionLBA
            writeEntry(at: catalog + 96, bootable: true, sectors: sectionSectors, lba: sectionEntryLBA)
        } else {
            writeEntry(at: catalog + 32, bootable: true, sectors: sectors, lba: bootLBA)
        }

        return Data(bytes)
    }

    // MARK: - ISO

    func testParsesLabelFileAndBootCatalog() throws {
        let disc = try DiscImage(data: makeISO())
        let info = disc.info

        XCTAssertEqual(info.format, .iso9660)
        XCTAssertEqual(info.volumeLabel, "IVM TEST ISO")
        XCTAssertEqual(info.sectorSize, 2048)
        XCTAssertEqual(info.sectorCount, 24)
        XCTAssertEqual(info.files, [DiscFile(path: "HELLO.TXT", size: 5)])
        XCTAssertTrue(info.bootable)
        XCTAssertEqual(info.bootEntries.count, 1)

        let entry = try XCTUnwrap(info.bootEntries.first)
        XCTAssertEqual(entry.platform, "x86")
        XCTAssertEqual(entry.loadLBA, 20)
        XCTAssertEqual(entry.sectorCount, 4)
        XCTAssertEqual(entry.loadSegment, 0x7C0)
        XCTAssertTrue(entry.bootable)

        XCTAssertTrue(info.summary.contains("ISO 9660"))
        XCTAssertTrue(info.summary.contains("IVM TEST ISO"))
        XCTAssertTrue(info.summary.contains("bootable (x86 El Torito)"))
        XCTAssertTrue(info.summary.contains("24 sectors"), "unexpected summary: \(info.summary)")
    }

    func testSectorReadAndDetection() throws {
        let data = makeISO()
        XCTAssertTrue(DiscImage.looksLikeISO(data))

        let disc = try DiscImage(data: data)
        XCTAssertEqual(disc.sector(16).count, 2048)
        XCTAssertEqual(Array(disc.sector(16)[0..<6]), [0x01, 0x43, 0x44, 0x30, 0x30, 0x31])
        XCTAssertTrue(disc.sector(9999).isEmpty, "out-of-range sectors must not trap")

        // The last sector is padded to a full logical sector.
        XCTAssertEqual(disc.sector(23).count, 2048)
    }

    // MARK: - Booting

    /// lui t0, 0x10000; then a store-immediate per character of "BOOTED\n"; ecall.
    private func bootProgram() -> [UInt32] {
        var words: [UInt32] = [0x1000_02B7]
        for character in Array("BOOTED\n".utf8) {
            words.append(0x0000_0313 | (UInt32(character) << 20)) // addi t1, x0, c
            words.append(0x0062_8023)                              // sb t1, 0(t0)
        }
        words.append(0x0000_0073)                                  // ecall
        return words
    }

    func testBootImageIsTheElToritoEntry() throws {
        let program = bootProgram()
        let disc = try DiscImage(data: makeISO(bootProgram: program))
        let boot = try XCTUnwrap(disc.bootImage(), "the catalog names a boot image")

        XCTAssertEqual(boot.entry.loadLBA, 20)
        XCTAssertEqual(boot.entry.sectorCount, 1, "\(program.count * 4) bytes is one virtual sector")
        XCTAssertEqual(boot.bytes.count, 512)

        let first = UInt32(boot.bytes[0]) | UInt32(boot.bytes[1]) << 8 | UInt32(boot.bytes[2]) << 16 | UInt32(boot.bytes[3]) << 24
        XCTAssertEqual(first, program[0], "the boot image must start at its load LBA")
    }

    func testBootsASectionEntryWhenTheDefaultIsNotBootable() throws {
        let disc = try DiscImage(data: makeISO(bootProgram: bootProgram(), sectionEntry: true))
        XCTAssertEqual(disc.info.bootEntries.count, 2, "the default entry and the section entry are both real")
        XCTAssertFalse(disc.info.bootEntries[0].bootable)

        let section = try XCTUnwrap(disc.info.bootEntries.last)
        XCTAssertTrue(section.bootable)
        XCTAssertEqual(section.platform, "PowerPC", "a section entry takes the header's platform")
        XCTAssertEqual(section.section, "RISC-V")
        XCTAssertEqual(section.mediaName, "no emulation")

        let boot = try XCTUnwrap(disc.bootImage(), "the section entry names the boot image")
        XCTAssertEqual(boot.entry.section, "RISC-V")
        XCTAssertEqual(boot.entry.loadLBA, 20)
        XCTAssertEqual(disc.info.preferredBootEntry?.section, "RISC-V")
    }

    func testPrefersARV32ELFSectionOverADefaultEntry() throws {
        let elf = try XCTUnwrap(Data(base64Encoded: ClangKernelFixture.elfBase64, options: .ignoreUnknownCharacters))
        let disc = try DiscImage(data: makeISO(
            bootProgram: bootProgram(),
            sectionEntry: true,
            defaultBootable: true,
            sectionBootData: elf
        ))
        XCTAssertEqual(disc.info.bootEntries.count, 2)
        XCTAssertTrue(disc.info.bootEntries[0].bootable, "the default entry is a real option")
        XCTAssertEqual(disc.info.bootImageKind, DiscInfo.BootImageKind.elf32RISCVCandidate, "the RISC-V section wins")
        XCTAssertEqual(disc.info.guestMedia, .riscv32)

        let boot = try XCTUnwrap(disc.bootImage())
        XCTAssertEqual(boot.entry.section, "RISC-V")
        XCTAssertEqual(boot.entry.loadLBA, 21)
        XCTAssertEqual(boot.bytes.count, 5632, "the ELF's 11 catalog sectors")
        XCTAssertEqual(Array(boot.bytes.prefix(4)), [0x7F, 0x45, 0x4C, 0x46])
    }

    func testPrefersALabeledRISCVSectionOverABootableDefault() throws {
        // The default entry is bootable x86, but a multi-platform builder can
        // name the section: the flat image there is the one meant for us.
        let disc = try DiscImage(data: makeISO(
            bootProgram: bootProgram(),
            sectionEntry: true,
            defaultBootable: true,
            sectionBootData: Data([0x13, 0x00, 0x00, 0x00]) // nop
        ))
        XCTAssertEqual(disc.info.bootImageKind, DiscInfo.BootImageKind.flat)
        XCTAssertEqual(disc.info.preferredBootEntry?.section, "RISC-V")
        XCTAssertEqual(disc.info.guestMedia, .riscv32)
        XCTAssertTrue(disc.info.canBootEngine)
        XCTAssertTrue(disc.info.summary.contains("RISC-V section"), "summary: \(disc.info.summary)")

        let boot = try XCTUnwrap(disc.bootImage())
        XCTAssertEqual(boot.entry.loadLBA, 21, "the labeled section, not the x86 default")
    }

    func testSkipsAnUnloadableEntryWhenAnotherBoots() throws {
        // A bootable default past EOF must not hide the valid section.
        let badDefault = try DiscImage(data: makeISO(
            bootProgram: bootProgram(),
            bootLBA: 9999,
            sectionEntry: true,
            defaultBootable: true,
            sectionBootData: Data([0x13, 0x00, 0x00, 0x00]),
            sectionLBA: 20
        ))
        XCTAssertEqual(badDefault.info.preferredBootEntry?.section, "RISC-V")
        XCTAssertTrue(badDefault.info.canBootEngine)
        XCTAssertNotNil(badDefault.bootImage())

        // The reverse: a valid default survives a labelled section past EOF.
        let badSection = try DiscImage(data: makeISO(
            bootProgram: bootProgram(),
            sectionEntry: true,
            defaultBootable: true,
            sectionBootData: Data([0x13, 0x00, 0x00, 0x00]),
            sectionLBA: 9999
        ))
        XCTAssertNil(badSection.info.preferredBootEntry?.section, "the unloadable section is skipped")
        XCTAssertEqual(badSection.info.preferredBootEntry?.loadLBA, 20)
        XCTAssertTrue(badSection.info.canBootEngine)
    }

    func testUEFIMediaIsStillAttempted() throws {
        var bytes = [UInt8](makeISO(bootProgram: bootProgram()))
        let catalog = 19 * 2048
        bytes[catalog + 1] = 0xEF // UEFI platform in the validation entry

        let disc = try DiscImage(data: Data(bytes))
        XCTAssertEqual(disc.info.guestMedia, .pc)
        XCTAssertTrue(disc.info.canBootEngine, "a PC-looking disc must still be attemptable")
        XCTAssertNotNil(disc.bootImage(), "its catalog entry is real even if the code is not RISC-V")
        XCTAssertTrue(disc.info.compatibilityNote.contains("not RISC-V"), "unexpected note: \(disc.info.compatibilityNote)")
    }

    func testSkipsASectionEntryExtension() throws {
        var bytes = [UInt8](makeISO(bootProgram: bootProgram(), sectionEntry: true))
        let catalog = 19 * 2048
        bytes[catalog + 66] = 2 // two section entries follow the header
        let first = catalog + 96
        let extensionRecord = first + 32
        let second = extensionRecord + 32
        bytes[first + 1] = 0x20 // bit 5: a Section Entry Extension follows
        bytes[extensionRecord] = 0x44
        for index in 0..<32 { bytes[second + index] = bytes[first + index] }
        bytes[second + 1] = 0x00

        let disc = try DiscImage(data: Data(bytes))
        XCTAssertEqual(disc.info.bootEntries.count, 3, "the default entry plus both section entries")
        XCTAssertTrue(disc.info.bootEntries[1].bootable)
        XCTAssertTrue(disc.info.bootEntries[2].bootable, "the entry after the extension must survive")
        XCTAssertEqual(disc.info.preferredBootEntry?.loadLBA, 20)
    }

    func testAnEntryAtLBAZeroIsNotBootable() throws {
        var bytes = [UInt8](makeISO(bootProgram: bootProgram()))
        let catalog = 19 * 2048
        let entry = catalog + 32
        for index in 8..<12 { bytes[entry + index] = 0 } // Load RBA = 0

        let disc = try DiscImage(data: Data(bytes))
        XCTAssertFalse(disc.info.bootable, "LBA 0 is the ISO header, not a boot image")
        XCTAssertNil(disc.bootImage())
    }

    func testELFElToritoImageIsReadWholeAndBoots() throws {
        let elf = try XCTUnwrap(Data(base64Encoded: ClangKernelFixture.elfBase64, options: .ignoreUnknownCharacters))
        // The catalog says four 512-byte sectors, less than the ELF's segment
        // needs; the loader has to read the file the headers describe.
        let disc = try DiscImage(data: makeISO(bootData: elf, sectorCount: 4))
        XCTAssertEqual(disc.info.bootImageKind, DiscInfo.BootImageKind.elf32RISCVCandidate)
        XCTAssertEqual(disc.info.guestMedia, .riscv32, "a real RV32 ELF outranks filename guesses")
        XCTAssertTrue(disc.info.canBootEngine)

        let boot = try XCTUnwrap(disc.bootImage())
        XCTAssertEqual(boot.entry.sectorCount, 4)
        XCTAssertEqual(boot.bytes.count, 4120, "the loader must read as far as the PT_LOAD segment")
        XCTAssertEqual(Array(boot.bytes.prefix(4)), [0x7F, 0x45, 0x4C, 0x46])

        let flat = try BootImage.flatImage(from: Data(boot.bytes))
        XCTAssertEqual(flat.count, 24)

        var spec = MachineSpec()
        spec.mode = .emulate
        spec.memoryMB = 32
        spec.bootSource = .disc
        let session = MachineSession(spec: spec, bootImage: { nil }, disc: { disc }, quietLimit: 5)
        session.start()
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline, !session.console.text.contains("H") {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        defer { session.stop() }

        let output = session.console.text
        XCTAssertTrue(output.contains("flattened to 24 bytes"), "the banner did not explain the flattening: \(output)")
        XCTAssertTrue(output.contains("H"), "the ISO's ELF never ran: \(output)")
    }

    /// The ISO path and the translator share one image: an ELF boot image
    /// flattened from a disc must run through ARM64 blocks when this host
    /// allows executable pages.
    func testDiscBootedELFCodeRunsUnderJITWhenAvailable() throws {
        let elf = try XCTUnwrap(Data(base64Encoded: ClangKernelFixture.elfBase64, options: .ignoreUnknownCharacters))
        let disc = try DiscImage(data: makeISO(bootData: elf))
        let boot = try XCTUnwrap(disc.bootImage())
        let flat = try BootImage.flatImage(from: Data(boot.bytes))

        let machine = RV32Machine(image: flat, memoryBytes: 4096, disc: disc, enableJIT: true)
        try XCTSkipUnless(machine.jitActive, "executable pages are refused on this host")
        XCTAssertEqual(machine.runSlice(200), "Guest exited (ecall)")
        XCTAssertTrue(machine.jitHasRun, "the disc's code never entered a translated block")
        XCTAssertEqual(String(decoding: machine.takeOutput(), as: UTF8.self), "H")
    }

    func testBootImageRejectsACatalogPastTheEnd() throws {
        let disc = try DiscImage(data: makeISO(bootProgram: bootProgram(), bootLBA: 9999))
        XCTAssertTrue(disc.info.bootable, "the catalog is still readable")
        XCTAssertFalse(disc.info.canBootEngine, "an entry past EOF must not be offered")
        XCTAssertNil(disc.bootImage(), "an LBA past EOF is not an image")
    }

    func testRefusesATruncatedELFImage() throws {
        let elf = try XCTUnwrap(Data(base64Encoded: ClangKernelFixture.elfBase64, options: .ignoreUnknownCharacters))
        let whole = makeISO(bootData: elf, sectorCount: 4)
        // Keep the ISO headers and catalog, cut the ELF off inside its load
        // segment. The loader used to zero-fill the rest and run it.
        let truncated = Data(whole.prefix(20 * 2048 + 100))

        let disc = try DiscImage(data: truncated)
        XCTAssertTrue(disc.info.bootable, "the catalog itself is intact")
        XCTAssertFalse(disc.info.canBootEngine, "the ELF's segments do not fit on the disc")
        XCTAssertNil(disc.bootImage(), "a truncated kernel must not be zero-filled")
    }

    /// The card said "no boot image", so the machine must not quietly boot the
    /// disc it happens to have attached.
    func testImageMachineWithAMissingBinDoesNotBootItsDisc() throws {
        let iso = try DiscImage(data: makeISO(bootProgram: bootProgram()))
        var spec = MachineSpec()
        spec.mode = .emulate
        spec.memoryMB = 32
        spec.bootSource = .image

        let session = MachineSession(spec: spec, bootImage: { nil }, disc: { iso })
        session.start()
        defer { session.stop() }

        guard case .halted(let reason) = session.state else {
            return XCTFail("expected a halt, got \(session.state)")
        }
        XCTAssertEqual(reason, "This machine has no boot image.")
        XCTAssertFalse(session.console.text.contains("booting the El Torito image"), "it booted a medium the user did not choose")
    }

    /// A disc image that never prints is indistinguishable from a hang, and the
    /// catalog cannot name its architecture, so the session stops it.
    func testSilentDiscBootIsStopped() throws {
        let iso = try DiscImage(data: makeISO(bootProgram: [0x0000_006F])) // jal x0, 0
        var spec = MachineSpec()
        spec.mode = .emulate
        spec.memoryMB = 32
        spec.bootSource = .disc

        let session = MachineSession(spec: spec, bootImage: { nil }, disc: { iso }, quietLimit: 0.3)
        session.start()
        defer { session.stop() }

        let deadline = Date().addingTimeInterval(6)
        var reason: String?
        while Date() < deadline {
            if case .halted(let stopped) = session.state {
                reason = stopped
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }

        let text = try XCTUnwrap(reason, "a silent disc boot was never stopped")
        XCTAssertTrue(text.contains("before printing anything"), "unexpected reason: \(text)")
    }

    func testOutOfRangeCatalogIsNamedNotBlamedOnAMissingCatalog() throws {
        let iso = try DiscImage(data: makeISO(bootProgram: bootProgram(), bootLBA: 9999))
        var spec = MachineSpec()
        spec.mode = .emulate
        spec.memoryMB = 32
        spec.bootSource = .disc

        let session = MachineSession(spec: spec, bootImage: { nil }, disc: { iso })
        session.start()
        defer { session.stop() }

        guard case .halted(let reason) = session.state else {
            return XCTFail("expected a halt, got \(session.state)")
        }
        XCTAssertTrue(reason.contains("outside the image file"), "unexpected reason: \(reason)")
    }

    func testDiscWithNoCatalogHasNoBootImage() throws {
        var bytes = [UInt8](repeating: 0, count: 24 * 2048)
        for (index, byte) in "CD001".utf8.enumerated() {
            bytes[16 * 2048 + 1 + index] = byte
        }
        let disc = try DiscImage(data: Data(bytes))
        XCTAssertNil(disc.bootImage())
    }

    /// The whole point: no `.bin`, a disc, and the machine runs the disc's code.
    func testMachineSessionBootsFromADisc() throws {
        let iso = try DiscImage(data: makeISO(bootProgram: bootProgram()))
        var spec = MachineSpec()
        spec.mode = .emulate
        spec.memoryMB = 32
        spec.usesDemoFirmware = false
        spec.bootSource = .disc

        let session = MachineSession(
            spec: spec,
            bootImage: { nil },
            disc: { iso }
        )
        session.start()

        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline, !session.console.text.contains("BOOTED") {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        defer { session.stop() }

        let output = session.console.text
        XCTAssertTrue(output.contains("booting the El Torito image"), "the banner never explained the disc boot: \(output)")
        XCTAssertTrue(output.contains("BOOTED"), "the disc's code never ran: \(output)")
    }

    func testRawImageDegradesGracefully() throws {
        var bytes = [UInt8](repeating: 0, count: 4096)
        for (index, byte) in "RAWDEMO.IMG".utf8.enumerated() {
            bytes[index] = byte
        }
        let disc = try DiscImage(data: Data(bytes))

        XCTAssertEqual(disc.info.format, .raw)
        XCTAssertEqual(disc.info.sectorSize, 512)
        XCTAssertEqual(disc.info.sectorCount, 8)
        XCTAssertEqual(disc.info.volumeLabel, "RAWDEMO.IMG")
        XCTAssertFalse(disc.info.bootable)
        XCTAssertTrue(disc.info.files.isEmpty)
        XCTAssertEqual(disc.sector(0).count, 512)
    }

    // MARK: - Boot-image architecture

    /// A minimal PE/COFF file: MZ, e_lfanew, PE signature, machine and the
    /// optional-header subsystem. This is the header a Windows or UEFI boot
    /// image actually starts with.
    private func peBootImage(subsystem: UInt16) -> Data {
        var bytes = [UInt8](repeating: 0, count: 4096)
        bytes[0] = 0x4D
        bytes[1] = 0x5A
        let pe = 0x80
        bytes[0x3C] = UInt8(pe)
        bytes[pe] = 0x50
        bytes[pe + 1] = 0x45
        bytes[pe + 2] = 0x00
        bytes[pe + 3] = 0x00
        bytes[pe + 4] = 0x64 // machine 0x8664, x86-64
        bytes[pe + 5] = 0x86
        let optional = pe + 24
        bytes[optional] = 0x0B // PE32+ magic
        bytes[optional + 1] = 0x02
        bytes[optional + 68] = UInt8(truncatingIfNeeded: subsystem)
        bytes[optional + 69] = UInt8(truncatingIfNeeded: subsystem >> 8)
        return Data(bytes)
    }

    func testPEBootImageIsIdentifiedByItsHeader() throws {
        let disc = try DiscImage(data: makeISO(bootData: peBootImage(subsystem: 3)))

        XCTAssertEqual(disc.info.bootArchitecture, .x86_64)
        XCTAssertTrue(disc.info.isForeignToThisEngine, "x86-64 is not this CPU")
        XCTAssertFalse(disc.info.bootsOnThisEngine, "loadable is not the same as executable")
        XCTAssertTrue(disc.info.canBootEngine, "the catalog entry itself is loadable")
        XCTAssertTrue(
            disc.info.compatibilityNote.contains("x86"),
            "unexpected verdict: \(disc.info.compatibilityNote)"
        )
    }

    func testUEFIBootImageIsIdentifiedByItsSubsystem() throws {
        let disc = try DiscImage(data: makeISO(bootData: peBootImage(subsystem: 10)))

        XCTAssertEqual(disc.info.bootArchitecture, .uefi)
        XCTAssertTrue(disc.info.isForeignToThisEngine)
        XCTAssertTrue(
            disc.info.compatibilityNote.contains("UEFI"),
            "unexpected verdict: \(disc.info.compatibilityNote)"
        )
    }

    func testRISCVBootImageIsNotForeign() throws {
        let elf = try XCTUnwrap(Data(base64Encoded: ClangKernelFixture.elfBase64, options: .ignoreUnknownCharacters))
        let disc = try DiscImage(data: makeISO(bootData: elf))

        XCTAssertEqual(disc.info.bootArchitecture, .riscv32)
        XCTAssertFalse(disc.info.isForeignToThisEngine)
        XCTAssertTrue(disc.info.bootsOnThisEngine)
    }

    /// Windows install media usually does not carry a PE at the El Torito
    /// entry: it carries `etfsboot.com`, a flat BIOS stub. The label still says
    /// what it is, and the session must refuse that too.
    private func relabelledISO(_ label: String, bootProgram: [UInt32]) -> Data {
        var bytes = [UInt8](makeISO(bootProgram: bootProgram))
        let pvd = 16 * 2048
        for index in 0..<32 {
            bytes[pvd + 40 + index] = 0x20
        }
        for (index, byte) in label.utf8.prefix(32).enumerated() {
            bytes[pvd + 40 + index] = byte
        }
        return Data(bytes)
    }

    /// The label is not the only signal: Windows media also carries
    /// `bootmgr` at the root, which is what real install discs look like.
    func testWindowsFileMarkerOnAFlatDiscIsRefusedWithoutAWindowsLabel() throws {
        let disc = try DiscImage(data: makeISO(bootProgram: bootProgram(), rootFileName: "BOOTMGR;1"))
        XCTAssertEqual(
            disc.info.guestMedia,
            .windows,
            "the file list identifies the medium even when the label does not"
        )
        XCTAssertEqual(disc.info.bootArchitecture, .flat)
        XCTAssertFalse(disc.info.bootsOnThisEngine)
    }

    func testWindowsFlatBootStubIsRefused() throws {
        let disc = try DiscImage(data: relabelledISO("WINDOWS 11", bootProgram: bootProgram()))
        XCTAssertEqual(disc.info.guestMedia, .windows)
        XCTAssertEqual(disc.info.bootArchitecture, .flat)
        XCTAssertTrue(disc.info.canBootEngine, "the stub itself is loadable")
        XCTAssertFalse(
            disc.info.bootsOnThisEngine,
            "a flat stub on Windows media is not RV32 code"
        )

        var spec = MachineSpec()
        spec.mode = .emulate
        spec.memoryMB = 32
        spec.usesDemoFirmware = false
        spec.bootSource = .disc

        let session = MachineSession(spec: spec, bootImage: { nil }, disc: { disc }, quietLimit: 5)
        session.start()
        defer { session.stop() }

        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, !session.console.text.contains("not started") {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertTrue(session.console.text.contains("not started"), "console: \(session.console.text)")
        XCTAssertFalse(
            session.console.text.contains("booting the El Torito image"),
            "a Windows boot stub must never be handed to the CPU"
        )
    }

    /// The whole point of reading the header: a Windows boot image must be
    /// stopped with an explanation, not executed as RISC-V.
    func testSessionRefusesAForeignBootImageBeforeRunningIt() throws {
        let disc = try DiscImage(data: makeISO(bootData: peBootImage(subsystem: 3)))
        var spec = MachineSpec()
        spec.mode = .emulate
        spec.memoryMB = 32
        spec.usesDemoFirmware = false
        spec.bootSource = .disc

        let session = MachineSession(spec: spec, bootImage: { nil }, disc: { disc }, quietLimit: 5)
        session.start()
        defer { session.stop() }

        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, !session.console.text.contains("not started") {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }

        XCTAssertEqual(session.state.label, "Halted")
        if case .halted(let reason) = session.state {
            XCTAssertTrue(reason.contains("x86-64"), "unexpected reason: \(reason)")
        } else {
            XCTFail("the session did not halt on a foreign boot image")
        }
        XCTAssertTrue(session.console.text.contains("not started"), "console: \(session.console.text)")
        XCTAssertFalse(
            session.console.text.contains("booting the El Torito image"),
            "the foreign image must never be handed to the CPU"
        )
    }

    func testEmptyImageThrows() {
        XCTAssertThrowsError(try DiscImage(data: Data())) { error in
            guard let discError = error as? DiscError, case .empty = discError else {
                return XCTFail("expected DiscError.empty, got \(error)")
            }
        }
    }

    func testTruncatedISOStillLoads() throws {
        var bytes = [UInt8](repeating: 0, count: 16 * 2048 + 6)
        for (index, byte) in "CD001".utf8.enumerated() {
            bytes[16 * 2048 + 1 + index] = byte
        }
        let disc = try DiscImage(data: Data(bytes))

        XCTAssertEqual(disc.info.format, .iso9660, "a truncated ISO is still an ISO")
        XCTAssertEqual(disc.info.volumeLabel, "Untitled disc")
        XCTAssertTrue(disc.info.files.isEmpty)
        XCTAssertFalse(disc.info.bootable)
        XCTAssertEqual(disc.info.sectorCount, 16)
    }
}
