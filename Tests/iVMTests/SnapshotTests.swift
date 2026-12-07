import XCTest

@testable import iVM

/// Saved states are the feature the roadmap promised next, and the one place a
/// bug silently corrupts a machine: a snapshot that restores a different CPU is
/// worse than no snapshot. These tests compare the restored machine against the
/// one that was saved, instruction by instruction.
final class SnapshotTests: XCTestCase {

    // MARK: - Helpers

    private func words(_ values: [UInt32]) -> [UInt8] {
        values.flatMap { word in
            [UInt8(truncatingIfNeeded: word),
             UInt8(truncatingIfNeeded: word >> 8),
             UInt8(truncatingIfNeeded: word >> 16),
             UInt8(truncatingIfNeeded: word >> 24)]
        }
    }

    /// lui t0, 0x80000; addi t1, x0, 7; sw t1, 0(t0); addi t0, t0, 0x100;
    /// csrw mtvec, t0; lui a1, 0x80000; lw a0, 0(a1).
    ///
    /// Five instructions set up a CSR and a value in RAM, then two read both
    /// back. Saving between them is exactly the case a snapshot must survive.
    private var program: [UInt8] {
        words([
            0x8000_02B7,
            0x0070_0313,
            0x0062_A023,
            0x1002_8293,
            0x3052_9073,
            0x8000_05B7,
            0x0005_A503,
        ])
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ivm-snapshot-\(UUID().uuidString)", isDirectory: true)
    }

    // MARK: - Format

    func testSavedStateHasTheDocumentedHeaderAndRAM() throws {
        let machine = RV32Machine(image: program, memoryBytes: 32 * 1024 * 1024, enableJIT: false)
        let data = machine.savedState()

        XCTAssertEqual(data.count, MachineSnapshot.headerBytes + 32 * 1024 * 1024)
        XCTAssertEqual(Array(data.prefix(4)), Array("IVMS".utf8))
        XCTAssertEqual(MachineSnapshot.memoryMB(in: data), 32)
        XCTAssertEqual(try MachineSnapshot.ramBytes(in: data), 32 * 1024 * 1024)
    }

    func testRestoredMachineMatchesTheSavedCPUAndRAM() throws {
        let original = RV32Machine(image: program, memoryBytes: 1 << 20, enableJIT: false)
        for _ in 0..<5 {
            XCTAssertNil(original.step())
        }

        let saved = original.savedState()
        let restored = try RV32Machine.machine(restoring: saved, disc: nil, enableJIT: false)

        XCTAssertEqual(restored.programCounter, original.programCounter)
        XCTAssertEqual(restored.memoryBytes, original.memoryBytes)
        for index in 0..<32 {
            XCTAssertEqual(
                restored.registerValue(index),
                original.registerValue(index),
                "register x\(index) did not survive the snapshot"
            )
        }
        XCTAssertEqual(restored.controlValue(0x305), 0x8000_0100, "mtvec did not survive the snapshot")

        // RAM: the store before the snapshot must be readable after it.
        XCTAssertNil(restored.step()) // lui a1, 0x80000
        XCTAssertNil(restored.step()) // lw a0, 0(a1)
        XCTAssertEqual(restored.registerValue(10), 7, "the saved RAM lost the stored word")
        XCTAssertEqual(restored.programCounter, original.programCounter + 8)
    }

    func testRestoredMachineKeepsRunningTheSameWay() throws {
        let original = RV32Machine(image: program, memoryBytes: 4096, enableJIT: false)
        for _ in 0..<5 { _ = original.step() }

        let restored = try RV32Machine.machine(
            restoring: original.savedState(),
            disc: nil,
            enableJIT: false
        )
        for _ in 0..<2 { _ = restored.step() }

        XCTAssertEqual(restored.registerValue(10), 7)
        XCTAssertEqual(restored.takeOutput(), original.takeOutput())
    }

    func testTruncatedSnapshotIsRefused() {
        let machine = RV32Machine(image: program, memoryBytes: 4096, enableJIT: false)
        let data = machine.savedState().dropLast(4)

        XCTAssertThrowsError(try MachineSnapshot.ramBytes(in: Data(data))) { error in
            guard case SnapshotError.corrupt(let reason)? = error as? SnapshotError else {
                return XCTFail("expected a corrupt-state error, got \(error)")
            }
            XCTAssertTrue(reason.contains("truncated"), "unexpected reason: \(reason)")
        }
    }

    func testForeignFileIsRefused() {
        let machine = RV32Machine(image: program, memoryBytes: 4096, enableJIT: false)
        var data = machine.savedState()
        data[0] = 0x58 // "XVMS"

        XCTAssertThrowsError(try MachineSnapshot.ramBytes(in: data)) { error in
            guard case SnapshotError.corrupt? = error as? SnapshotError else {
                return XCTFail("expected a corrupt-state error, got \(error)")
            }
        }
    }

    func testNewerFormatIsRefusedRatherThanMisread() {
        let machine = RV32Machine(image: program, memoryBytes: 4096, enableJIT: false)
        var data = machine.savedState()
        data[4] = 0x02 // version 2

        XCTAssertThrowsError(try MachineSnapshot.ramBytes(in: data)) { error in
            guard case SnapshotError.corrupt(let reason)? = error as? SnapshotError else {
                return XCTFail("expected a corrupt-state error, got \(error)")
            }
            XCTAssertTrue(reason.contains("version"), "unexpected reason: \(reason)")
        }
    }

    // MARK: - Storage

    func testStoreWritesListsAndRemovesAState() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let machine = RV32Machine(image: program, memoryBytes: 1 << 20, enableJIT: false)
        let summary = try SnapshotStore.write(machine.savedState(), named: "  Booted  ", to: directory)

        XCTAssertEqual(summary.name, "Booted", "the store trims the name")
        XCTAssertEqual(summary.memoryMB, 1)
        XCTAssertEqual(summary.byteCount, MachineSnapshot.headerBytes + (1 << 20))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: SnapshotStore.url(for: summary, in: directory).path
        ))

        let listed = SnapshotStore.load(from: directory)
        XCTAssertEqual(listed.map(\.id), [summary.id])
        XCTAssertEqual(listed.first?.name, "Booted")

        SnapshotStore.remove(summary, from: directory)
        XCTAssertTrue(SnapshotStore.load(from: directory).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: SnapshotStore.url(for: summary, in: directory).path
        ))
    }

    // MARK: - Session

    /// End to end through the worker: a running machine writes a state, the
    /// session pauses, and a second session restores it paused.
    func testSessionSavesAndRestoresAState() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        var spec = MachineSpec()
        spec.mode = .emulate
        spec.memoryMB = 32
        spec.bootSource = .image
        spec.wantsJIT = false

        let session = MachineSession(
            spec: spec,
            bootImage: { FirmwareImage.program },
            stateDirectory: directory
        )
        session.start()
        defer { session.stop() }

        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline, !session.console.text.contains("iVM core") {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertTrue(session.console.text.contains("iVM core"), "the machine never booted")

        let saved = expectation(description: "state written")
        var result: Result<SnapshotSummary, Error>?
        Task {
            do {
                result = .success(try await session.saveState(named: "Booted once"))
            } catch {
                result = .failure(error)
            }
            saved.fulfill()
        }
        wait(for: [saved], timeout: 15)

        let summary = try XCTUnwrap(try result?.get(), "saveState failed: \(String(describing: result))")
        XCTAssertEqual(summary.name, "Booted once")
        let pauseDeadline = Date().addingTimeInterval(3)
        while Date() < pauseDeadline, session.state != .paused {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(session.state, .paused, "a saved machine must be paused, not silently running")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: SnapshotStore.url(for: summary, in: directory).path
        ))

        let restoredSession = MachineSession(
            spec: spec,
            bootImage: { FirmwareImage.program },
            stateDirectory: directory
        )
        restoredSession.restore(summary)
        defer { restoredSession.stop() }

        let restoreDeadline = Date().addingTimeInterval(8)
        while Date() < restoreDeadline, !restoredSession.console.text.contains("restored") {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(restoredSession.state, .paused)
        XCTAssertTrue(
            restoredSession.console.text.contains("restored \"Booted once\""),
            "the console did not say what was restored: \(restoredSession.console.text)"
        )
        XCTAssertTrue(
            restoredSession.console.text.contains("paused at"),
            "the console did not say the CPU is paused: \(restoredSession.console.text)"
        )

        // Stop vetoes a restore that has not reached its delayed start yet:
        // the next Start must boot the medium, not quietly restore the state
        // the user just stopped.
        let vetoedSession = MachineSession(
            spec: spec,
            bootImage: { FirmwareImage.program },
            stateDirectory: directory
        )
        vetoedSession.restore(summary)
        vetoedSession.stop()
        vetoedSession.start()
        defer { vetoedSession.stop() }

        let vetoDeadline = Date().addingTimeInterval(8)
        while Date() < vetoDeadline, !vetoedSession.console.text.contains("iVM core") {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertTrue(
            vetoedSession.console.text.contains("iVM core"),
            "Start after Stop did not boot the medium: \(vetoedSession.console.text)"
        )
        XCTAssertFalse(
            vetoedSession.console.text.contains("restored"),
            "a stopped restore came back: \(vetoedSession.console.text)"
        )
    }

    /// A machine that was never started has no CPU state to write.
    func testSavingAStoppedMachineFailsWithAnExplanation() throws {
        var spec = MachineSpec()
        spec.mode = .emulate
        spec.memoryMB = 32
        let session = MachineSession(
            spec: spec,
            bootImage: { FirmwareImage.program },
            stateDirectory: temporaryDirectory()
        )

        let done = expectation(description: "refused")
        var failure: Error?
        Task {
            do {
                _ = try await session.saveState(named: "Nothing")
            } catch {
                failure = error
            }
            done.fulfill()
        }
        wait(for: [done], timeout: 5)

        guard case SnapshotError.notRunning? = failure as? SnapshotError else {
            return XCTFail("expected notRunning, got \(String(describing: failure))")
        }
    }
}
