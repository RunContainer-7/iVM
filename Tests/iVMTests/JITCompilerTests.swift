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

    func testJITSignExtendsByteAndHalfLoads() throws {
        let program = encode([
            lui(5, 0x80000),
            addi(5, 5, 256),
            addi(6, 0, 0x80),
            store(0, 6, 5, 0),         // sb 0x80
            load(0, 10, 5, 0),         // lb  -> 0xFFFF_FF80
            load(4, 11, 5, 0),         // lbu -> 0x0000_0080
            lui(6, 0x8),               // 0x8000
            store(1, 6, 5, 2),         // sh 0x8000
            load(1, 12, 5, 2),         // lh  -> 0xFFFF_8000
            load(5, 13, 5, 2),         // lhu -> 0x0000_8000
            0x0000_0073,
        ])
        let machine = RV32Machine(image: program, memoryBytes: 4096)
        try XCTSkipUnless(machine.jitActive, "executable pages are refused on this host")

        XCTAssertEqual(machine.runSlice(200), "Guest exited (ecall)")
        XCTAssertEqual(machine.registerValue(10), 0xFFFF_FF80, "lb must sign-extend")
        XCTAssertEqual(machine.registerValue(11), 0x0000_0080, "lbu must zero-extend")
        XCTAssertEqual(machine.registerValue(12), 0xFFFF_8000, "lh must sign-extend")
        XCTAssertEqual(machine.registerValue(13), 0x0000_8000, "lhu must zero-extend")
    }

    func testJITWritesToX0AreDiscarded() throws {
        let program = encode([
            addi(0, 0, 5),             // addi x0, x0, 5
            add(0, 0, 0),              // add  x0, x0, x0
            addi(10, 0, 1),            // a0 = 1, from a zero register
            0x0000_0073,
        ])
        let machine = RV32Machine(image: program, memoryBytes: 4096)
        try XCTSkipUnless(machine.jitActive, "executable pages are refused on this host")

        XCTAssertEqual(machine.runSlice(100), "Guest exited (ecall)")
        XCTAssertEqual(machine.registerValue(0), 0, "x0 must stay zero")
        XCTAssertEqual(machine.registerValue(10), 1)
    }

    func testJITJalrLinksAndJumps() throws {
        let program = encode([
            auipc(5, 0),
            addi(5, 5, 16),            // target = 16
            jalr(1, 5, 0),             // ra = 12, pc = 16
            addi(10, 0, 99),           // skipped
            addi(10, 0, 7),            // a0 = 7
            0x0000_0073,
        ])
        let machine = RV32Machine(image: program, memoryBytes: 4096)
        try XCTSkipUnless(machine.jitActive, "executable pages are refused on this host")

        XCTAssertEqual(machine.runSlice(100), "Guest exited (ecall)")
        XCTAssertEqual(machine.registerValue(10), 7, "jalr must jump to its target")
        XCTAssertEqual(machine.registerValue(1), RV32Machine.ramBase + 12, "jalr must write pc + 4")
    }

    func testJITTimerInterruptSurvivesTranslation() throws {
        // A machine-mode timer handler; the loop runs through generated blocks.
        let program = encode([
            auipc(5, 0),
            addi(5, 5, 56),            // mtvec = 56 (the handler)
            csrw(0x305, 5),            // mtvec
            addi(6, 0, 0x80),
            csrw(0x304, 6),            // mie.MTIE
            addi(6, 0, 8),
            csrw(0x300, 6),            // mstatus.MIE
            lui(6, 0x02000),
            addi(6, 6, 8),             // mtimecmp low
            addi(7, 0, 20),
            store(2, 7, 6, 0),
            store(2, 0, 6, 4),         // high word = 0
            addi(11, 11, 1),           // loop
            jal(0, 0),                 // jump to itself
            addi(12, 12, 1),           // handler
            0x3020_0073,               // mret
        ])
        let machine = RV32Machine(image: program, memoryBytes: 4096)
        try XCTSkipUnless(machine.jitActive, "executable pages are refused on this host")

        XCTAssertNil(machine.runSlice(4_000), "the handler should keep running")
        XCTAssertEqual(machine.controlValue(0x342), 0x8000_0007, "mcause should be the machine timer")
        XCTAssertGreaterThanOrEqual(machine.registerValue(12), 1, "the handler never ran")
    }

    func testJITStopsAtTheEndOfRAM() throws {
        // The last word fits: base + size - 4.
        let lastWord = encode([
            lui(5, 0x80001),
            addi(5, 5, -4),
            addi(6, 0, 7),
            store(2, 6, 5, 0),
            load(2, 7, 5, 0),
            0x0000_0073,
        ])
        let tail = RV32Machine(image: lastWord, memoryBytes: 4096)
        try XCTSkipUnless(tail.jitActive, "executable pages are refused on this host")
        XCTAssertEqual(tail.runSlice(100), "Guest exited (ecall)")
        XCTAssertEqual(tail.registerValue(7), 7)

        // A word starting three bytes before the end does not.
        let overrun = encode([
            lui(5, 0x80001),
            addi(5, 5, -3),
            addi(6, 0, 7),
            store(2, 6, 5, 0),
            0x0000_0073,
        ])
        let wordPast = RV32Machine(image: overrun, memoryBytes: 4096)
        let wordReason = wordPast.runSlice(100)
        XCTAssertTrue(wordReason?.contains("Segmentation fault") == true, "got: \(wordReason ?? "nil")")

        // And a byte exactly at the end does not either.
        let bytePast = RV32Machine(image: encode([
            lui(5, 0x80001),
            addi(6, 0, 7),
            store(0, 6, 5, 0),
            0x0000_0073,
        ]), memoryBytes: 4096)
        let byteReason = bytePast.runSlice(100)
        XCTAssertTrue(byteReason?.contains("Segmentation fault") == true, "got: \(byteReason ?? "nil")")
    }

    func testSealedReadWritePageExecutes() throws {
        let size = 4096
        guard let page = JITSupport.mapReadWrite(size: size) else {
            throw XCTSkip("the host refused a read-write page")
        }
        defer { JITSupport.release(page, size: size) }

        page.assumingMemoryBound(to: UInt32.self)[0] = ARM64.ret
        XCTAssertTrue(JITSupport.seal(page, size: size), "mprotect to read-execute failed")
        ivm_icache_invalidate(page, MemoryLayout<UInt32>.size)

        typealias Function = @convention(c) () -> Void
        unsafeBitCast(page, to: Function.self)()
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

    private func auipc(_ rd: UInt32, _ upper: UInt32) -> UInt32 {
        (upper << 12) | (rd << 7) | 0x17
    }

    private func jal(_ rd: UInt32, _ offset: Int32) -> UInt32 {
        let raw = UInt32(bitPattern: offset)
        let imm20 = (raw >> 20) & 1
        let imm10to1 = (raw >> 1) & 0x3FF
        let imm11 = (raw >> 11) & 1
        let imm19to12 = (raw >> 12) & 0xFF
        return (imm20 << 31) | (imm19to12 << 12) | (imm11 << 20) | (imm10to1 << 21) | (rd << 7) | 0x6F
    }

    private func jalr(_ rd: UInt32, _ rs1: UInt32, _ immediate: Int32) -> UInt32 {
        (UInt32(bitPattern: immediate) << 20) | (rs1 << 15) | (rd << 7) | 0x67
    }

    private func csrw(_ csr: UInt32, _ rs1: UInt32) -> UInt32 {
        (csr << 20) | (rs1 << 15) | (1 << 12) | 0x73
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
