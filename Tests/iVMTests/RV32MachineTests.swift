import XCTest

@testable import iVM

/// These run on a real Swift toolchain, which is the point: the reference CPU
/// used to generate the firmware is Python, and a shared misunderstanding
/// would pass there and fail here.
final class RV32MachineTests: XCTestCase {
    private func run(_ machine: RV32Machine, cycles: Int) -> String? {
        for _ in 0..<cycles {
            if let reason = machine.step() { return reason }
        }
        return nil
    }

    private func output(_ machine: RV32Machine) -> String {
        String(decoding: machine.takeOutput(), as: UTF8.self)
    }

    func testFirmwarePrintsBanner() {
        let machine = RV32Machine(image: FirmwareImage.program, memoryBytes: 1 << 20)
        XCTAssertNil(run(machine, cycles: 20_000), "the firmware should not halt while printing")

        let text = output(machine)
        XCTAssertTrue(text.contains("iVM core 0.1"), "missing banner, got: \(text)")
        XCTAssertTrue(text.contains("RISC-V RV32I"), "missing ISA line, got: \(text)")
    }

    func testFirmwareEchoesUpperCase() {
        let machine = RV32Machine(image: FirmwareImage.program, memoryBytes: 1 << 20)
        _ = run(machine, cycles: 20_000)
        _ = machine.takeOutput()

        machine.receive(Array("hello world\n".utf8))
        _ = run(machine, cycles: 200_000)

        XCTAssertEqual(output(machine), "HELLO WORLD\n")
    }

    func testBusFaultOnUnmappedRead() {
        // lw a0, 0(zero)
        let machine = RV32Machine(image: [0x03, 0x25, 0x00, 0x00], memoryBytes: 4096)
        let reason = machine.step()
        XCTAssertNotNil(reason)
        XCTAssertTrue(reason?.contains("Segmentation fault") == true, "got: \(reason ?? "nil")")
    }

    func testEcallHaltsTheMachine() {
        // ecall
        let machine = RV32Machine(image: [0x73, 0x00, 0x00, 0x00], memoryBytes: 4096)
        XCTAssertEqual(machine.step(), "Guest exited (ecall)")
    }

    func testArithmeticWrapsInsteadOfTrapping() {
        let image: [UInt8] = [
            0x13, 0x05, 0xF0, 0xFF, // addi a0, zero, -1
            0x93, 0x05, 0x15, 0x00, // addi a1, a0, 1
        ]
        let machine = RV32Machine(image: image, memoryBytes: 4096)

        XCTAssertNil(machine.step())
        XCTAssertEqual(machine.registerValue(10), 0xFFFF_FFFF)

        XCTAssertNil(machine.step())
        XCTAssertEqual(machine.registerValue(11), 0, "0xFFFFFFFF &+ 1 must wrap to zero")
    }

    func testArithmeticShiftKeepsTheSign() {
        let image: [UInt8] = [
            0x13, 0x05, 0x80, 0xFF, // addi a0, zero, -8
            0x93, 0x55, 0x25, 0x40, // srai a1, a0, 2
            0x13, 0x56, 0x25, 0x00, // srli a2, a0, 2
        ]
        let machine = RV32Machine(image: image, memoryBytes: 4096)

        XCTAssertNil(machine.step())
        XCTAssertNil(machine.step())
        XCTAssertEqual(machine.registerValue(11), 0xFFFF_FFFE, "srai must sign-extend")

        XCTAssertNil(machine.step())
        XCTAssertEqual(machine.registerValue(12), 0x3FFF_FFFE, "srli must zero-fill")
    }

    func testByteRoundTripThroughRam() {
        // lui   a1, 0x80000    a1 = RAM base
        // addi  a1, a1, 1024  scratch address past the program
        // addi  a2, zero, 90
        // sb    a2, 0(a1)
        // lbu   a0, 0(a1)
        // ecall
        let program: [UInt8] = [
            0xB7, 0x05, 0x00, 0x80,
            0x93, 0x85, 0x05, 0x40,
            0x13, 0x06, 0xA0, 0x05,
            0x23, 0x80, 0xC5, 0x00,
            0x03, 0xC5, 0x05, 0x00,
            0x73, 0x00, 0x00, 0x00,
        ]
        let machine = RV32Machine(image: program, memoryBytes: 4096)

        XCTAssertEqual(machine.step(reasonFor: 6), "Guest exited (ecall)")
        XCTAssertEqual(machine.registerValue(10), 90, "the byte did not survive the round trip")
    }
}
