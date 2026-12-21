import XCTest
import Darwin

@testable import iVM

/// The fault guard is the last line of defence against a translated block
/// that faults on a device: the signal must come back as a value, not close
/// the app.
final class JITFaultGuardTests: XCTestCase {

    func testAGuardedBlockReturnsItsNextPCAndFaultIsZero() {
        let block: JITFaultGuard.Function = { state, _, _ in
            state[10] = state[10] + 1
            return 0x8000_0004
        }
        var state = [UInt32](repeating: 0, count: 33)
        state[10] = 41
        var ram = [UInt8](repeating: 0, count: 4096)

        let result = state.withUnsafeMutableBufferPointer { stateBuffer in
            ram.withUnsafeMutableBytes { ramBuffer in
                JITFaultGuard.call(
                    block,
                    state: stateBuffer.baseAddress!,
                    ramSize: UInt32(ramBuffer.count),
                    ram: ramBuffer.baseAddress!
                )
            }
        }
        XCTAssertEqual(result.fault, 0)
        XCTAssertEqual(result.nextPC, 0x8000_0004)
        XCTAssertEqual(state[10], 42)
    }

    func testAFaultingBlockReturnsTheSignalAndTheNextCallStillWorks() {
        let exploding: JITFaultGuard.Function = { _, _, _ in
            // Address 0x1000 is unmapped in the simulator (the first page is
            // reserved), so this store raises SIGSEGV exactly where generated
            // code would fault on a device.
            let bad = UnsafeMutableRawPointer(bitPattern: 0x1000)!
            bad.assumingMemoryBound(to: UInt32.self).pointee = 1
            return 0
        }
        let fine: JITFaultGuard.Function = { _, _, _ in 0x8000_0008 }
        var state = [UInt32](repeating: 0, count: 33)
        var ram = [UInt8](repeating: 0, count: 4096)

        let faulted = state.withUnsafeMutableBufferPointer { stateBuffer in
            ram.withUnsafeMutableBytes { ramBuffer in
                JITFaultGuard.call(
                    exploding,
                    state: stateBuffer.baseAddress!,
                    ramSize: UInt32(ramBuffer.count),
                    ram: ramBuffer.baseAddress!
                )
            }
        }
        XCTAssertEqual(
            faulted.fault,
            SIGSEGV,
            "a fault in generated code must come back as a signal, not close the process"
        )
        XCTAssertEqual(faulted.nextPC, 0)

        let after = state.withUnsafeMutableBufferPointer { stateBuffer in
            ram.withUnsafeMutableBytes { ramBuffer in
                JITFaultGuard.call(
                    fine,
                    state: stateBuffer.baseAddress!,
                    ramSize: UInt32(ramBuffer.count),
                    ram: ramBuffer.baseAddress!
                )
            }
        }
        XCTAssertEqual(after.fault, 0, "the guard must work again after a fault")
        XCTAssertEqual(after.nextPC, 0x8000_0008)
    }
}
