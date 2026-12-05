import XCTest

@testable import iVM

/// The translator, checked two ways: the encodings are pinned to real ARM64
/// words, and the generated code is executed against the interpreter.
///
/// The execution tests skip on a host that refuses executable pages — the same
/// condition the app detects. On CI's Apple-silicon simulator the pages are
/// allowed, so the ARM64 path runs for real.
final class JITCompilerTests: XCTestCase {

    // MARK: - Encodings

    func testPinnedEncodings() {
        XCTAssertEqual(ARM64.ldrW(9, 19, 128), 0xB940_8269)
        XCTAssertEqual(ARM64.strW(9, 19, 128), 0xB900_8269)
        XCTAssertEqual(ARM64.addReg32(9, 9, 10), 0x0B0A_0129)
        XCTAssertEqual(ARM64.subReg32(9, 9, 10), 0x4B0A_0129)
        XCTAssertEqual(ARM64.mul32(9, 9, 10), 0x1B0A_7D29)
        XCTAssertEqual(ARM64.lslv32(9, 9, 10), 0x1ACA_2129)
        XCTAssertEqual(ARM64.cmpReg32(9, 10), 0x6B0A_013F)
        XCTAssertEqual(ARM64.cset(9, ARM64.lt), 0x1A9F_A7E9)
        XCTAssertEqual(ARM64.movz(22, 0x8000, shift: 16), 0x52B0_0016)
        XCTAssertEqual(ARM64.stpPre(19, 20, 31, offset: -16), 0xA9BF_53F3)
        XCTAssertEqual(ARM64.ldpPost(19, 20, 31, offset: 16), 0xA8C1_53F3)
        XCTAssertEqual(ARM64.bCond(ARM64.lt, 2), 0x5400_004B)
        XCTAssertEqual(ARM64.ret, 0xD65F_03C0)
    }

    func testCompilerWrapsABlockInAPrologueAndRet() {
        // addi t0, x0, 1; ecall
        let program = encode([addi(5, 0, 1), 0x0000_0073])
        var compiler = ARM64BlockCompiler(start: 0x8000_0000) { address in
            let offset = Int(address &- 0x8000_0000)
            guard offset >= 0, offset + 4 <= program.count else { return nil }
            return UInt32(program[offset])
                | (UInt32(program[offset + 1]) << 8)
                | (UInt32(program[offset + 2]) << 16)
                | (UInt32(program[offset + 3]) << 24)
        }
        guard let block = compiler.compile() else {
            return XCTFail("the compiler refused a block of plain ALU")
        }
        XCTAssertEqual(block.words.first, ARM64.stpPre(19, 20, 31, offset: -16))
        XCTAssertEqual(block.words.last, ARM64.ret)
        XCTAssertEqual(block.instructions, 1, "ecall is not part of the block")
    }

    // MARK: - Execution

    func testJITRunsAComputeLoop() throws {
        let program = encode([
            addi(5, 0, 10),            // t0 = 10
            addi(6, 0, 0),             // t1 = 0
            add(6, 6, 5),              // loop: t1 += t0
            addi(5, 5, -1),            // t0 -= 1
            branch(1, 5, 0, -8),       // bne t0, zero, loop
            0x0000_0073,               // ecall
        ])
        let jit = RV32Machine(image: program, memoryBytes: 4096)
        try XCTSkipUnless(jit.jitActive, "executable pages are refused on this host")

        XCTAssertEqual(jit.runSlice(400), "Guest exited (ecall)")
        XCTAssertEqual(jit.registerValue(6), 55, "the translated loop produced the wrong sum")

        let interpreter = RV32Machine(image: program, memoryBytes: 4096, enableJIT: false)
        XCTAssertEqual(interpreter.runSlice(400), "Guest exited (ecall)")
        XCTAssertEqual(interpreter.registerValue(6), 55, "the interpreter and the JIT disagree")
    }

    func testJITLoadsAndStoresGuestRAM() throws {
        let program = encode([
            lui(5, 0x80000),           // 0x8000_0000
            addi(5, 5, 256),           // inside RAM
            addi(6, 0, 42),
            store(2, 6, 5, 0),         // sw t1, 0(t0)
            load(2, 7, 5, 0),          // lw t2, 0(t0)
            0x0000_0073,
        ])
        let jit = RV32Machine(image: program, memoryBytes: 4096)
        try XCTSkipUnless(jit.jitActive, "executable pages are refused on this host")

        XCTAssertEqual(jit.runSlice(100), "Guest exited (ecall)")
        XCTAssertEqual(jit.registerValue(7), 42)
    }

    func testJITAndInterpreterAgreeOnTheFirmware() throws {
        let jit = RV32Machine(image: FirmwareImage.program, memoryBytes: 1 << 20)
        try XCTSkipUnless(jit.jitActive, "executable pages are refused on this host")
        let interpreter = RV32Machine(image: FirmwareImage.program, memoryBytes: 1 << 20, enableJIT: false)

        let typed = Array("hello\n".utf8)
        jit.receive(typed)
        interpreter.receive(typed)

        for _ in 0..<40 {
            XCTAssertNil(jit.runSlice(5_000))
            XCTAssertNil(interpreter.runSlice(5_000))
        }

        let jitOutput = String(decoding: jit.takeOutput(), as: UTF8.self)
        let interpreterOutput = String(decoding: interpreter.takeOutput(), as: UTF8.self)
        XCTAssertFalse(interpreterOutput.isEmpty, "the firmware printed nothing")
        XCTAssertEqual(jitOutput, interpreterOutput, "translated firmware diverged from the interpreter")
    }

    func testJITFallsBackForSyscalls() throws {
        let message = Array("ok".utf8)
        let program = encode([
            lui(11, 0x80000),
            addi(11, 11, 36),
            addi(10, 0, 1),
            addi(12, 0, 2),
            addi(17, 0, 64),
            0x0000_0073,               // ecall: write
            addi(17, 0, 93),
            addi(10, 0, 0),
            0x0000_0073,               // ecall: exit
        ]) + message
        let machine = RV32Machine(image: program, memoryBytes: 4096)
        machine.simulateSyscalls = true
        try XCTSkipUnless(machine.jitActive, "executable pages are refused on this host")

        XCTAssertEqual(machine.runSlice(200), "Guest exited (status 0)")
        XCTAssertEqual(String(decoding: machine.takeOutput(), as: UTF8.self), "ok")
    }

    // MARK: - Program encoding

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

    private func add(_ rd: UInt32, _ rs1: UInt32, _ rs2: UInt32) -> UInt32 {
        (rs2 << 20) | (rs1 << 15) | (rd << 7) | 0x33
    }

    private func load(_ funct3: UInt32, _ rd: UInt32, _ rs1: UInt32, _ immediate: Int32) -> UInt32 {
        ((UInt32(bitPattern: immediate) & 0xFFF) << 20) | (rs1 << 15) | (funct3 << 12) | (rd << 7) | 0x03
    }

    private func store(_ funct3: UInt32, _ rs2: UInt32, _ rs1: UInt32, _ immediate: Int32) -> UInt32 {
        let raw = UInt32(bitPattern: immediate)
        let high = (raw >> 5) & 0x7F
        let low = raw & 0x1F
        return (high << 25) | (rs2 << 20) | (rs1 << 15) | (funct3 << 12) | (low << 7) | 0x23
    }

    private func branch(_ funct3: UInt32, _ rs1: UInt32, _ rs2: UInt32, _ offset: Int32) -> UInt32 {
        let raw = UInt32(bitPattern: offset)
        let imm12 = (raw >> 12) & 1
        let imm11 = (raw >> 11) & 1
        let imm10to5 = (raw >> 5) & 0x3F
        let imm4to1 = (raw >> 1) & 0xF
        var word = (imm12 << 31) |
            (imm10to5 << 25) |
            (rs2 << 20) |
            (rs1 << 15) |
            (funct3 << 12) |
            (imm4to1 << 8) |
            (imm11 << 7) |
            0x63
        word &= 0xFFFF_FFFF
        return word
    }
}
