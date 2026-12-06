import XCTest

@testable import iVM

/// The 0.2.0 engine: multiply/divide, machine-mode CSRs, traps, a timer, the
/// read-only disc window and Simulate mode's syscalls.
///
/// Programs are encoded here in Swift rather than pasted as hex, so a mistake
/// in the test is a mistake in the encoding helper — not a magic number nobody
/// can check.
final class EngineFeatureTests: XCTestCase {

    // MARK: - Encoding helpers

    private func words(_ values: [UInt32]) -> [UInt8] {
        values.flatMap { word in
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

    private func storeWord(_ rs2: UInt32, _ rs1: UInt32, _ immediate: Int32) -> UInt32 {
        let raw = UInt32(bitPattern: immediate)
        let high = (raw >> 5) & 0x7F
        let low = raw & 0x1F
        return (high << 25) | (rs2 << 20) | (rs1 << 15) | (2 << 12) | (low << 7) | 0x23
    }

    private func loadWord(_ rd: UInt32, _ rs1: UInt32, _ immediate: Int32) -> UInt32 {
        ((UInt32(bitPattern: immediate) & 0xFFF) << 20) | (rs1 << 15) | (2 << 12) | (rd << 7) | 0x03
    }

    private func registerOp(_ funct7: UInt32, _ rs2: UInt32, _ rs1: UInt32, _ funct3: UInt32, _ rd: UInt32) -> UInt32 {
        (funct7 << 25) | (rs2 << 20) | (rs1 << 15) | (funct3 << 12) | (rd << 7) | 0x33
    }

    private func csr(_ funct3: UInt32, _ address: UInt32, _ rs1: UInt32, _ rd: UInt32) -> UInt32 {
        (address << 20) | (rs1 << 15) | (funct3 << 12) | (rd << 7) | 0x73
    }

    private let ecall: UInt32 = 0x0000_0073
    private let a0: UInt32 = 10
    private let a1: UInt32 = 11
    private let a2: UInt32 = 12
    private let t0: UInt32 = 5
    private let t1: UInt32 = 6
    private let t2: UInt32 = 7
    private let t3: UInt32 = 28

    // MARK: - M extension

    func testMultiplyProducesLowWord() {
        let program = words([
            addi(a1, 0, 7),
            addi(a2, 0, 6),
            registerOp(0x01, a2, a1, 0, a0),
            ecall,
        ])
        let machine = RV32Machine(image: program, memoryBytes: 4096)
        XCTAssertEqual(machine.step(reasonFor: 4), "Guest exited (ecall)")
        XCTAssertEqual(machine.registerValue(Int(a0)), 42)
    }

    func testMultiplyHighSignedAndUnsigned() {
        // -2^31 × 2 = -2^32, so the high word is all ones.
        let signed = words([
            lui(a1, 0x80000),
            addi(a2, 0, 2),
            registerOp(0x01, a2, a1, 1, a0),
            ecall,
        ])
        let signedMachine = RV32Machine(image: signed, memoryBytes: 4096)
        XCTAssertEqual(signedMachine.step(reasonFor: 4), "Guest exited (ecall)")
        XCTAssertEqual(signedMachine.registerValue(Int(a0)), 0xFFFF_FFFF)

        let unsigned = words([
            addi(a1, 0, -1), // 0xFFFFFFFF
            addi(a2, 0, 2),
            registerOp(0x01, a2, a1, 3, a0), // mulhu
            ecall,
        ])
        let unsignedMachine = RV32Machine(image: unsigned, memoryBytes: 4096)
        XCTAssertEqual(unsignedMachine.step(reasonFor: 4), "Guest exited (ecall)")
        XCTAssertEqual(unsignedMachine.registerValue(Int(a0)), 1)
    }

    func testDivideByZeroFollowsTheSpec() {
        let program = words([
            addi(a1, 0, 5),
            addi(a2, 0, 0),
            registerOp(0x01, a2, a1, 4, a0), // div
            ecall,
        ])
        let machine = RV32Machine(image: program, memoryBytes: 4096)
        XCTAssertEqual(machine.step(reasonFor: 4), "Guest exited (ecall)")
        XCTAssertEqual(machine.registerValue(Int(a0)), 0xFFFF_FFFF)
    }

    func testDivideOverflowAndRemainder() {
        let program = words([
            lui(a1, 0x80000),          // INT_MIN
            addi(a2, 0, -1),           // -1
            registerOp(0x01, a2, a1, 4, a0), // div
            ecall,
        ])
        let machine = RV32Machine(image: program, memoryBytes: 4096)
        XCTAssertEqual(machine.step(reasonFor: 4), "Guest exited (ecall)")
        XCTAssertEqual(machine.registerValue(Int(a0)), 0x8000_0000, "INT_MIN / -1 must stay INT_MIN")

        let remainder = words([
            lui(a1, 0x80000),
            addi(a1, a1, 7),           // INT_MIN + 7 = -2147483641
            addi(a2, 0, 10),
            registerOp(0x01, a2, a1, 6, a0), // rem
            ecall,
        ])
        let remainderMachine = RV32Machine(image: remainder, memoryBytes: 4096)
        XCTAssertEqual(remainderMachine.step(reasonFor: 5), "Guest exited (ecall)")
        XCTAssertEqual(remainderMachine.registerValue(Int(a0)), UInt32(bitPattern: -1))
    }

    // MARK: - CSRs and traps

    func testCSRWriteThenRead() {
        let program = words([
            lui(a1, 0x12345),
            addi(a1, a1, 0x678),
            csr(1, 0x340, a1, 0),   // csrrw mscratch, a1
            csr(2, 0x340, 0, a0),   // csrrs a0, mscratch, x0
            ecall,
        ])
        let machine = RV32Machine(image: program, memoryBytes: 4096)
        XCTAssertEqual(machine.step(reasonFor: 5), "Guest exited (ecall)")
        XCTAssertEqual(machine.registerValue(Int(a0)), 0x1234_5678)
    }

    func testEcallTrapsAndMretResumesTheGuest() {
        // A real handler: record that it ran, skip the ecall, clear mtvec so
        // the *next* ecall halts, then mret. If mret were missing, execution
        // would never reach the addi at byte 16.
        //
        //   0 → 0    lui   t0, 0x80000
        //   1 → 4    addi  t0, t0, 28    handler at byte 28
        //   2 → 8    csrrw mtvec, t0
        //   3 → 12   ecall               traps: mepc = 12
        //   4 → 16   addi  a0, x0, 1    runs only after a successful mret
        //   5 → 20   ecall               mtvec is 0 by now, so this halts
        //   6 → 24   nop
        //   7 → 28   addi  a1, x0, 9     handler
        //   8 → 32   csrrw t1, mepc, x0
        //   9 → 36   addi  t1, t1, 4
        //  10 → 40   csrrw mepc, t1
        //  11 → 44   csrrw mtvec, x0
        //  12 → 48   mret
        let program = words([
            lui(t0, 0x80000),
            addi(t0, t0, 28),
            csr(1, 0x305, t0, 0),
            ecall,
            addi(a0, 0, 1),
            ecall,
            0x0000_0013,
            addi(a1, 0, 9),
            csr(1, 0x341, 0, t1),
            addi(t1, t1, 4),
            csr(1, 0x341, t1, 0),
            csr(1, 0x305, 0, 0),
            0x3020_0073,
        ])
        let machine = RV32Machine(image: program, memoryBytes: 4096)

        XCTAssertEqual(machine.step(reasonFor: 60), "Guest exited (ecall)")
        XCTAssertEqual(machine.registerValue(Int(a1)), 9, "the trap handler never ran")
        XCTAssertEqual(machine.registerValue(Int(a0)), 1, "mret did not resume at the instruction after the ecall")
        XCTAssertEqual(machine.controlValue(0x300) & 0x80, 0x80, "mret must set MPIE, per the ISA")
        XCTAssertEqual(machine.controlValue(0x342), 11, "mcause should be M-mode ecall")
    }

    func testTimerInterruptIsDelivered() {
        // Layout, byte offset in brackets:
        //   [0]  lui  t0, 0x02000        timer base (0x0200_0000, not 0x2000_0000)
        //   [4]  addi t1, x0, 4          mtimecmp = 4
        //   [8]  sw   t1, 8(t0)
        //   [12] sw   x0, 12(t0)
        //   [16] addi t2, x0, 128        mie.MTIE
        //   [20] csrrw mie, t2
        //   [24] addi t2, x0, 8          mstatus.MIE
        //   [28] csrrw mstatus, t2
        //   [32] lui  t3, 0x80000
        //   [36] addi t3, t3, 52         handler at byte 52
        //   [40] csrrw mtvec, t3
        //   [44] jal  x0, 0               spin: only a trap can reach the handler
        //   [48] nop
        //   [52] addi a1, x0, 3           handler
        //   [56] csrrw mtvec, x0
        //   [60] ecall
        let program = words([
            lui(t0, 0x02000),
            addi(t1, 0, 4),
            storeWord(t1, t0, 8),
            storeWord(0, t0, 12),
            addi(t2, 0, 128),
            csr(1, 0x304, t2, 0),
            addi(t2, 0, 8),
            csr(1, 0x300, t2, 0),
            lui(t3, 0x80000),
            addi(t3, t3, 52),
            csr(1, 0x305, t3, 0),
            0x0000_006F,
            0x0000_0013,
            addi(a1, 0, 3),
            csr(1, 0x305, 0, 0),
            ecall,
        ])
        let machine = RV32Machine(image: program, memoryBytes: 4096)

        XCTAssertEqual(machine.step(reasonFor: 200), "Guest exited (ecall)")
        XCTAssertEqual(machine.registerValue(Int(a1)), 3, "the timer interrupt never reached the handler")
        XCTAssertEqual(machine.controlValue(0x342), 0x8000_0007, "mcause should be a machine timer interrupt")
    }

    // MARK: - Disc device

    func testDiscSectorWindow() {
        // Raw disc: four 512-byte sectors, sector 1 starts with DE AD BE EF.
        var bytes = [UInt8](repeating: 0, count: 2048)
        bytes[512] = 0xDE
        bytes[513] = 0xAD
        bytes[514] = 0xBE
        bytes[515] = 0xEF
        guard let disc = try? DiscImage(data: Data(bytes)) else {
            return XCTFail("the raw disc did not load")
        }
        XCTAssertEqual(disc.info.sectorSize, 512)

        // A 12-bit immediate cannot hold 0x1000, so build the window address
        // with lui rather than pretending the offset fits.
        let program = words([
            lui(t0, 0x10001),          // 0x1000_1000, the device
            addi(t1, 0, 1),
            storeWord(t1, t0, 0),      // LBA = 1
            lui(t2, 0x10002),          // 0x1000_2000, the window
            loadWord(a0, t2, 0),
            ecall,
        ])
        let machine = RV32Machine(image: program, memoryBytes: 4096, disc: disc)
        XCTAssertEqual(machine.step(reasonFor: 8), "Guest exited (ecall)")
        XCTAssertEqual(machine.registerValue(Int(a0)), 0xEFBE_ADDE)
    }

    // MARK: - Simulate mode

    func testSimulateWriteAndExitSyscalls() {
        // 16 instructions = 64 bytes, then the message at byte 64.
        let program = words([
            lui(a1, 0x80000),
            addi(a1, a1, 36),  // the message starts after these 9 instructions
            addi(a0, 0, 1),
            addi(a2, 0, 5),
            addi(17, 0, 64),   // a7 = write
            ecall,
            addi(17, 0, 93),   // a7 = exit
            addi(a0, 0, 7),
            ecall,
        ]) + Array("hello".utf8)

        let machine = RV32Machine(image: program, memoryBytes: 4096)
        machine.simulateSyscalls = true

        XCTAssertEqual(machine.step(reasonFor: 40), "Guest exited (status 7)")
        XCTAssertEqual(String(decoding: machine.takeOutput(), as: UTF8.self), "hello")
    }

    // MARK: - Modes and records

    func testModeAvailabilityIsHonest() {
        XCTAssertFalse(MachineMode.virtualise.isSupported, "iOS has no hypervisor to drive")
        XCTAssertNotNil(MachineMode.virtualise.unavailableReason)
        XCTAssertTrue(MachineMode.teleoperate.isSupported, "Teleoperate is a working RFB client")
        XCTAssertNil(MachineMode.teleoperate.unavailableReason)
        XCTAssertTrue(MachineMode.emulate.isSupported)
        XCTAssertTrue(MachineMode.simulate.isSupported)
        XCTAssertNil(MachineMode.emulate.unavailableReason)
        XCTAssertTrue(MachineMode.emulate.runsLocally)
        XCTAssertTrue(MachineMode.simulate.runsLocally)
        XCTAssertFalse(MachineMode.teleoperate.runsLocally, "no code runs on this phone")
    }

    func testLegacyRecordsDefaultToJITAndNoRemote() throws {
        let legacy = Data(#"{"memoryMB":64,"usesDemoFirmware":true}"#.utf8)
        let spec = try JSONDecoder().decode(MachineSpec.self, from: legacy)
        XCTAssertTrue(spec.wantsJIT, "0.3.x machines translated when the kernel allowed it")
        XCTAssertNil(spec.remote)
    }

    func testRemoteSpecificationRoundTrips() throws {
        var spec = MachineSpec()
        spec.mode = .teleoperate
        spec.remote = RemoteConfiguration(host: "desk.lan", port: 5902, viewOnly: true, scaling: .actual)
        spec.wantsJIT = false

        let restored = try JSONDecoder().decode(MachineSpec.self, from: JSONEncoder().encode(spec))
        XCTAssertEqual(restored.mode, .teleoperate)
        XCTAssertEqual(restored.remote?.host, "desk.lan")
        XCTAssertEqual(restored.remote?.port, 5902)
        XCTAssertEqual(restored.remote?.viewOnly, true)
        XCTAssertEqual(restored.remote?.scaling, .actual)
        XCTAssertFalse(restored.wantsJIT)
    }

    /// The loader is the seam between the record and the session: if it picks
    /// the wrong medium, the machine boots the wrong thing and no other test
    /// would notice.
    func testVirtualMachineLoadsTheSelectedBootSource() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        var spec = MachineSpec()
        spec.mode = .emulate
        spec.bootSource = .demo
        let demo = VirtualMachine(id: UUID(), name: "demo", createdAt: Date(), spec: spec, folder: folder)
        XCTAssertEqual(demo.loadBootImage(), FirmwareImage.program)
        XCTAssertEqual(demo.provenance, "demo firmware")

        try Data([0xAA, 0xBB, 0xCC, 0xDD]).write(to: demo.bootImageURL)

        spec.bootSource = .image
        let image = VirtualMachine(id: UUID(), name: "image", createdAt: Date(), spec: spec, folder: folder)
        XCTAssertEqual(image.loadBootImage(), [0xAA, 0xBB, 0xCC, 0xDD])
        XCTAssertEqual(image.provenance, "custom image")

        spec.bootSource = .disc
        let disc = VirtualMachine(id: UUID(), name: "disc", createdAt: Date(), spec: spec, folder: folder)
        XCTAssertNil(disc.loadBootImage(), "a disc machine must not silently boot boot.bin")

        // Simulate runs the program whatever the boot source says.
        spec.mode = .simulate
        spec.bootSource = .demo
        let simulate = VirtualMachine(id: UUID(), name: "sim", createdAt: Date(), spec: spec, folder: folder)
        XCTAssertEqual(simulate.loadBootImage(), [0xAA, 0xBB, 0xCC, 0xDD], "Simulate must run the program, not firmware")

        try FileManager.default.removeItem(at: demo.bootImageURL)
        XCTAssertNil(simulate.loadBootImage(), "Simulate with no program must not fall back to firmware")
    }

    func testLegacyRecordsGetTheRightBootSource() throws {
        let decoder = JSONDecoder()

        let demo = Data(#"{"architecture":"riscv32","memoryMB":64,"usesDemoFirmware":true}"#.utf8)
        XCTAssertEqual(try decoder.decode(MachineSpec.self, from: demo).bootSource, .demo)

        let image = Data(#"{"memoryMB":64,"usesDemoFirmware":false}"#.utf8)
        XCTAssertEqual(try decoder.decode(MachineSpec.self, from: image).bootSource, .image)

        var disc = MachineSpec()
        disc.bootSource = .disc
        let round = try decoder.decode(MachineSpec.self, from: JSONEncoder().encode(disc))
        XCTAssertEqual(round.bootSource, .disc, "a disc-only machine must survive a save and reload")
    }

    func testLegacyMachineRecordDecodesAsEmulate() throws {
        let json = """
        {"architecture":"riscv32","memoryMB":64,"usesDemoFirmware":true}
        """
        let spec = try JSONDecoder().decode(MachineSpec.self, from: Data(json.utf8))
        XCTAssertEqual(spec.mode, .emulate)
        XCTAssertEqual(spec.memoryMB, 64)
    }

    func testMachineRecordRoundTripsMode() throws {
        var spec = MachineSpec()
        spec.mode = .simulate
        spec.memoryMB = 96
        let data = try JSONEncoder().encode(spec)
        let restored = try JSONDecoder().decode(MachineSpec.self, from: data)
        XCTAssertEqual(restored.mode, .simulate)
        XCTAssertEqual(restored.memoryMB, 96)
    }
}
