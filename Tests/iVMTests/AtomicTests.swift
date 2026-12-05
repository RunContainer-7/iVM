import XCTest

@testable import iVM

/// The app says RV32IMA. A custom kernel is exactly where lr/sc and amos show
/// up, so the A extension is tested directly rather than assumed.
final class AtomicTests: XCTestCase {

    func testAMOAddReturnsTheOldWord() {
        let program = encode([
            lui(5, 0x80000),       // t0 = 0x8000_0000
            addi(5, 5, 0x100),     // t0 = 0x8000_0100, in RAM
            addi(6, 0, 5),         // t1 = 5
            addi(7, 0, 7),         // t2 = 7
            storeWord(6, 5, 0),    // mem[t0] = 5
            amo(0x00, rd: 28, rs2: 7, rs1: 5), // t3 = amoadd.w(t0, t2)
            loadWord(29, 5, 0),    // t4 = mem[t0]
            0x0000_0073,           // ecall
        ])
        let machine = RV32Machine(image: program, memoryBytes: 4096, enableJIT: false)
        XCTAssertEqual(machine.step(reasonFor: 20), "Guest exited (ecall)")
        XCTAssertEqual(machine.registerValue(28), 5, "amoadd did not return the old word")
        XCTAssertEqual(machine.registerValue(29), 12, "amoadd did not store the sum")
    }

    func testLoadReservedStoreConditionalSucceedsOnce() {
        let program = encode([
            lui(5, 0x80000),
            addi(5, 5, 0x100),     // t0 = 0x8000_0100
            addi(6, 0, 9),         // t1 = 9
            lr(28, 5),             // t3 = lr.w(t0)
            sc(29, 6, 5),          // t4 = sc.w(t0, t1), succeeds
            loadWord(30, 5, 0),    // t5 = mem[t0]
            sc(31, 6, 5),          // t6 = sc.w with no reservation, fails
            0x0000_0073,
        ])
        let machine = RV32Machine(image: program, memoryBytes: 4096, enableJIT: false)
        XCTAssertEqual(machine.step(reasonFor: 20), "Guest exited (ecall)")
        XCTAssertEqual(machine.registerValue(28), 0, "lr.w did not read the zeroed word")
        XCTAssertEqual(machine.registerValue(29), 0, "the first sc.w did not succeed")
        XCTAssertEqual(machine.registerValue(30), 9, "sc.w did not store the value")
        XCTAssertEqual(machine.registerValue(31), 1, "sc.w without a reservation did not fail")
    }

    func testMISAClaimsTheExtensionsTheDecoderHas() {
        let machine = RV32Machine(image: [0x73, 0x00, 0x00, 0x00], memoryBytes: 4096, enableJIT: false)
        let misa = machine.controlValue(0x301)
        XCTAssertEqual(misa & 0x100, 0x100, "MISA does not claim I")
        XCTAssertEqual(misa & 0x1000, 0x1000, "MISA does not claim M")
        XCTAssertEqual(misa & 0x1, 0x1, "MISA does not claim A")
    }

    func testAnEmptyImageFitsTheSmallestMachine() throws {
        XCTAssertNoThrow(try BootImage.validateFit(imageBytes: 0, ramBytes: 32 * 1024 * 1024))
    }

    func testAnImageLargerThanRAMIsRejected() {
        XCTAssertThrowsError(try BootImage.validateFit(imageBytes: 40 * 1024 * 1024, ramBytes: 32 * 1024 * 1024)) { error in
            XCTAssertTrue(error.localizedDescription.contains("32 MB"), "got: \(error.localizedDescription)")
        }
    }

    // MARK: - Encoding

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

    private func storeWord(_ rs2: UInt32, _ rs1: UInt32, _ immediate: Int32) -> UInt32 {
        let raw = UInt32(bitPattern: immediate)
        let high = (raw >> 5) & 0x7F
        let low = raw & 0x1F
        return (high << 25) | (rs2 << 20) | (rs1 << 15) | (2 << 12) | (low << 7) | 0x23
    }

    private func loadWord(_ rd: UInt32, _ rs1: UInt32, _ immediate: Int32) -> UInt32 {
        ((UInt32(bitPattern: immediate) & 0xFFF) << 20) | (rs1 << 15) | (2 << 12) | (rd << 7) | 0x03
    }

    private func lr(_ rd: UInt32, _ rs1: UInt32) -> UInt32 {
        (0x02 << 27) | (rs1 << 15) | (2 << 12) | (rd << 7) | 0x2F
    }

    private func sc(_ rd: UInt32, _ rs2: UInt32, _ rs1: UInt32) -> UInt32 {
        (0x03 << 27) | (rs2 << 20) | (rs1 << 15) | (2 << 12) | (rd << 7) | 0x2F
    }

    private func amo(_ funct5: UInt32, rd: UInt32, rs2: UInt32, rs1: UInt32) -> UInt32 {
        (funct5 << 27) | (rs2 << 20) | (rs1 << 15) | (2 << 12) | (rd << 7) | 0x2F
    }
}
