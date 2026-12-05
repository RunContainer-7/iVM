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
    private func makeISO(bootProgram: [UInt32] = [], bootLBA: UInt32 = 20) -> Data {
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

        // Boot catalog: a 32-byte validation entry, then the initial entry.
        // There is no count field — a parser that reads one is reading the
        // first entry's boot indicator instead.
        let catalog = 19 * sector
        bytes[catalog] = 0x01
        bytes[catalog + 1] = 0x00 // x86
        bytes[catalog + 30] = 0x55
        bytes[catalog + 31] = 0xAA
        let entry = catalog + 32
        bytes[entry] = 0x88 // bootable
        bytes[entry + 1] = 0x00 // no emulation
        put16(0x7C0, at: entry + 2)
        let bootBytes = bootProgram.isEmpty ? 2048 : bootProgram.count * 4
        put16(UInt16((bootBytes + 511) / 512), at: entry + 6)
        put32(bootLBA, at: entry + 8)

        let imageStart = Int(bootLBA) * sector
        if imageStart >= 0, imageStart + bootProgram.count * 4 <= bytes.count {
            for (index, word) in bootProgram.enumerated() {
                put32(word, at: imageStart + index * 4)
            }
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

    func testBootImageRejectsACatalogPastTheEnd() throws {
        let disc = try DiscImage(data: makeISO(bootProgram: bootProgram(), bootLBA: 9999))
        XCTAssertTrue(disc.info.bootable, "the catalog is still readable")
        XCTAssertNil(disc.bootImage(), "an LBA past EOF is not an image")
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
        XCTAssertTrue(text.contains("without printing anything"), "unexpected reason: \(text)")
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
