import XCTest

@testable import iVM

/// A hobby OS usually builds an ELF. iVM boots flat bytes at the RAM base, so
/// these tests pin the flattening and then run the result through the CPU.
final class BootImageTests: XCTestCase {

    func testFlatBinaryPassesThrough() throws {
        let bytes: [UInt8] = [0x13, 0x00, 0x00, 0x00]
        XCTAssertEqual(try BootImage.flatImage(from: Data(bytes)), bytes)
    }

    func testELFIsFlattenedAndRuns() throws {
        // Write "hi\n" to the UART, then halt.
        let program = encode([
            lui(5, 0x10000),       // t0 = 0x1000_0000
            addi(6, 0, 104),       // 'h'
            storeByte(6, 5, 0),
            addi(6, 0, 105),       // 'i'
            storeByte(6, 5, 0),
            addi(6, 0, 10),        // '\n'
            storeByte(6, 5, 0),
            0x0000_0073,           // ecall
        ])
        let elf = makeELF(program: program, memoryBytes: program.count + 16)
        let flat = try BootImage.flatImage(from: elf)

        XCTAssertEqual(flat.count, program.count + 16, "the .bss tail was not reserved")
        XCTAssertEqual(Array(flat.prefix(program.count)), program)
        XCTAssertEqual(Array(flat.suffix(16)), [UInt8](repeating: 0, count: 16), "the .bss tail is not zero")

        let machine = RV32Machine(image: flat, memoryBytes: 4096, enableJIT: false)
        XCTAssertEqual(machine.registerValue(2), 0x8000_1000, "a fresh machine does not start with a stack at the top of RAM")
        XCTAssertEqual(machine.step(reasonFor: 100), "Guest exited (ecall)")
        XCTAssertEqual(String(decoding: machine.takeOutput(), as: UTF8.self), "hi\n")
    }

    func testACompilerBuiltELFIsFlattenedAndRuns() throws {
        let data = try XCTUnwrap(Data(base64Encoded: ClangKernelFixture.elfBase64, options: .ignoreUnknownCharacters))
        XCTAssertEqual(data.count, 5312, "the compiler-built fixture changed size")

        let flat = try BootImage.flatImage(from: data)
        XCTAssertEqual(flat.count, 24, "the PT_LOAD segment is 24 bytes: six 32-bit instructions")
        XCTAssertEqual(Array(flat.prefix(4)), [0xB7, 0x02, 0x00, 0x10], "the entry instruction did not survive")

        let machine = RV32Machine(image: flat, memoryBytes: 4096, enableJIT: false)
        XCTAssertEqual(machine.step(reasonFor: 20), "Guest exited (ecall)")
        XCTAssertEqual(String(decoding: machine.takeOutput(), as: UTF8.self), "H")
    }

    func testAMachineRefusesAnImageLargerThanItsRAM() {
        let machine = RV32Machine(image: [UInt8](repeating: 0, count: 8192), memoryBytes: 4096, enableJIT: false)
        XCTAssertEqual(machine.step(), "Boot image is 8192 bytes, larger than 4096 bytes of RAM")
    }

    func testRejectsAPositionIndependentExecutable() {
        let elf = makeELF(program: [0x73, 0x00, 0x00, 0x00], type: 3)
        XCTAssertThrowsError(try BootImage.flatImage(from: elf)) { error in
            XCTAssertTrue(error.localizedDescription.contains("position-independent"), "got: \(error.localizedDescription)")
        }
    }

    func testRejectsAnotherArchitecture() {
        let elf = makeELF(program: [0x73, 0x00, 0x00, 0x00], machine: 62) // x86-64
        XCTAssertThrowsError(try BootImage.flatImage(from: elf)) { error in
            XCTAssertTrue(error.localizedDescription.contains("not RISC-V"), "got: \(error.localizedDescription)")
        }
    }

    func testRejectsAnEntryPointOtherThanTheRAMBase() {
        let elf = makeELF(program: [0x73, 0x00, 0x00, 0x00], entry: BootImage.ramBase + 4)
        XCTAssertThrowsError(try BootImage.flatImage(from: elf)) { error in
            XCTAssertTrue(error.localizedDescription.contains("entry point"), "got: \(error.localizedDescription)")
        }
    }

    func testRejectsASegmentBelowRAM() {
        let elf = makeELF(program: [0x73, 0x00, 0x00, 0x00], segmentAddress: 0x7FFF_0000)
        XCTAssertThrowsError(try BootImage.flatImage(from: elf)) { error in
            XCTAssertTrue(error.localizedDescription.contains("below the RAM base"), "got: \(error.localizedDescription)")
        }
    }

    func testRejectsAnELFWithoutBytesAtTheEntryPoint() {
        // The entry is right, but the only loadable segment starts later, so
        // booting would execute zeros.
        let elf = makeELF(program: [0x73, 0x00, 0x00, 0x00], segmentAddress: BootImage.ramBase + 0x100)
        XCTAssertThrowsError(try BootImage.flatImage(from: elf)) { error in
            XCTAssertTrue(error.localizedDescription.contains("entry point"), "got: \(error.localizedDescription)")
        }
    }

    func testRejectsCompressedInstructions() {
        let elf = makeELF(program: [0x73, 0x00, 0x00, 0x00], flags: 0x1)
        XCTAssertThrowsError(try BootImage.flatImage(from: elf)) { error in
            XCTAssertTrue(error.localizedDescription.contains("compressed"), "got: \(error.localizedDescription)")
        }
    }

    func testRejectsAHardwareFloatABI() {
        let elf = makeELF(program: [0x73, 0x00, 0x00, 0x00], flags: 0x4)
        XCTAssertThrowsError(try BootImage.flatImage(from: elf)) { error in
            XCTAssertTrue(error.localizedDescription.contains("floating-point"), "got: \(error.localizedDescription)")
        }
    }

    func testFlattensTwoSegments() throws {
        let code: [UInt8] = [0x73, 0x00, 0x00, 0x00]
        let data: [UInt8] = [1, 2, 3, 4]
        let elf = makeELF(program: code, secondSegment: data)
        let flat = try BootImage.flatImage(from: elf)

        XCTAssertEqual(flat.count, 0x1004, "the gap between segments was not preserved")
        XCTAssertEqual(Array(flat[0..<code.count]), code)
        XCTAssertEqual(Array(flat[0x1000..<0x1004]), data)
        XCTAssertEqual(flat[code.count..<0x1000].count, 0x1000 - code.count)
        XCTAssertTrue(flat[code.count..<0x1000].allSatisfy { $0 == 0 }, "the gap was not zeroed")
    }

    // MARK: - ELF32 builder

    private func makeELF(
        program: [UInt8],
        memoryBytes: Int? = nil,
        type: UInt16 = 2,
        machine: UInt16 = 243,
        entry: UInt32 = 0x8000_0000,
        segmentAddress: UInt32 = 0x8000_0000,
        flags: UInt32 = 0,
        secondSegment: [UInt8]? = nil
    ) -> Data {
        let headerCount = secondSegment == nil ? 1 : 2
        let programOffset = 52 + 32 * headerCount
        let memory = UInt32(memoryBytes ?? program.count)
        var data = Data()

        data.append(contentsOf: [0x7F, 0x45, 0x4C, 0x46])
        data.append(contentsOf: [1, 1, 1, 0])
        data.append(contentsOf: [UInt8](repeating: 0, count: 8))
        append(type, to: &data)
        append(machine, to: &data)
        append(UInt32(1), to: &data)                  // e_version
        append(entry, to: &data)
        append(UInt32(52), to: &data)                 // e_phoff
        append(UInt32(0), to: &data)                  // e_shoff
        append(flags, to: &data)                      // e_flags
        append(UInt16(52), to: &data)                 // e_ehsize
        append(UInt16(32), to: &data)                 // e_phentsize
        append(UInt16(headerCount), to: &data)        // e_phnum
        append(UInt16(0), to: &data)                  // e_shentsize
        append(UInt16(0), to: &data)                  // e_shnum
        append(UInt16(0), to: &data)                  // e_shstrndx

        append(UInt32(1), to: &data)                  // PT_LOAD
        append(UInt32(programOffset), to: &data)
        append(segmentAddress, to: &data)
        append(segmentAddress, to: &data)
        append(UInt32(program.count), to: &data)
        append(memory, to: &data)
        append(UInt32(7), to: &data)                  // R | W | X
        append(UInt32(4), to: &data)

        if let secondSegment = secondSegment {
            append(UInt32(1), to: &data)              // PT_LOAD
            append(UInt32(programOffset + program.count), to: &data)
            append(UInt32(0x8000_1000), to: &data)
            append(UInt32(0x8000_1000), to: &data)
            append(UInt32(secondSegment.count), to: &data)
            append(UInt32(secondSegment.count), to: &data)
            append(UInt32(6), to: &data)              // R | W
            append(UInt32(4), to: &data)
        }

        data.append(contentsOf: program)
        if let secondSegment = secondSegment {
            data.append(contentsOf: secondSegment)
        }
        return data
    }

    private func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    // MARK: - RV32 encoding

    private func encode(_ words: [UInt32]) -> [UInt8] {
        words.flatMap { word in
            [UInt8(truncatingIfNeeded: word),
             UInt8(truncatingIfNeeded: word >> 8),
             UInt8(truncatingIfNeeded: word >> 16),
             UInt8(truncatingIfNeeded: word >> 24)]
        }
    }

    private func lui(_ rd: UInt32, _ upper: UInt32) -> UInt32 {
        (upper << 12) | (rd << 7) | 0x37
    }

    private func addi(_ rd: UInt32, _ rs1: UInt32, _ immediate: Int32) -> UInt32 {
        ((UInt32(bitPattern: immediate) & 0xFFF) << 20) | (rs1 << 15) | (rd << 7) | 0x13
    }

    private func storeByte(_ rs2: UInt32, _ rs1: UInt32, _ immediate: Int32) -> UInt32 {
        let raw = UInt32(bitPattern: immediate)
        let high = (raw >> 5) & 0x7F
        let low = raw & 0x1F
        return (high << 25) | (rs2 << 20) | (rs1 << 15) | (low << 7) | 0x23
    }
}
