import Foundation

/// A saved machine state on disk: the CPU, its CSRs, the timer and RAM.
///
/// The format is deliberately a fixed little-endian header followed by the RAM
/// bytes, so a state written by one build can be read by the next one without a
/// parser library, and a truncated file is refused instead of half-restored.
///
///     offset  size  field
///     0       4     "IVMS"
///     4       2     version (1)
///     6       2     reserved
///     8       4     RAM bytes
///     12      4     pc
///     16      128   x0–x31
///     144     28    mstatus, mie, mtvec, mepc, mcause, mtval, mscratch
///     172     8     mtime
///     180     8     mtimecmp
///     188     8     cycles
///     196     4     disc LBA
///     200     1     timer pending
///     201     7     reserved
///     208     n     RAM
enum MachineSnapshot {
    static let magic: [UInt8] = Array("IVMS".utf8)
    static let version: UInt16 = 1
    static let headerBytes = 208

    static func hasMagic(_ data: Data) -> Bool {
        guard data.count >= headerBytes else { return false }
        return Array(data.prefix(4)) == magic
    }

    /// The RAM size from the header alone, before the RAM is read. A restore
    /// uses this to check the process memory budget without holding the whole
    /// saved state in memory first.
    static func headerRAMBytes(_ header: Data) throws -> Int {
        guard hasMagic(header) else {
            throw SnapshotError.corrupt("this file is not an iVM saved state")
        }
        let reader = SnapshotReader(header)
        guard let version = reader.u16(4) else {
            throw SnapshotError.corrupt("the saved state has no version")
        }
        guard version == Self.version else {
            throw SnapshotError.corrupt("saved state version \(version) cannot be read by this build")
        }
        guard let bytes = reader.u32(8).map(Int.init), bytes > 0 else {
            throw SnapshotError.corrupt("the saved state has no memory size")
        }
        guard bytes <= MachineSpec.maximumMemoryBytes else {
            throw SnapshotError.corrupt("the saved state asks for \(bytes / (1024 * 1024)) MB, more than this app allocates")
        }
        guard bytes % 4096 == 0 else {
            throw SnapshotError.corrupt("the saved state's memory size is not a whole number of pages")
        }
        return bytes
    }

    /// A saved state is exactly its header plus the RAM it names.
    static func validateFileSize(bytes: Int, fileSize: Int) throws {
        guard fileSize == headerBytes + bytes else {
            throw SnapshotError.corrupt(
                fileSize < headerBytes + bytes
                    ? "the saved state is truncated"
                    : "the saved state has trailing bytes"
            )
        }
    }

    /// The RAM size stored in the header, after checking the file can actually
    /// contain that much.
    static func ramBytes(in data: Data) throws -> Int {
        let bytes = try headerRAMBytes(data)
        try validateFileSize(bytes: bytes, fileSize: data.count)
        return bytes
    }

    static func memoryMB(in data: Data) -> Int {
        guard let bytes = try? ramBytes(in: data) else { return 0 }
        return bytes / (1024 * 1024)
    }
}

enum SnapshotError: LocalizedError, Equatable {
    case notRunning
    case busy
    case noStorage
    case corrupt(String)
    case memoryChanged(haveMB: Int, needMB: Int)
    case writeFailed(String)
    case unsupported

    var errorDescription: String? {
        switch self {
        case .notRunning:
            return "Start the machine before saving its state. There is no CPU state to write until then."
        case .unsupported:
            return "Saved states are available for RISC-V machines only. An x86-64 machine runs in QEMU, whose state is not saved."
        case .busy:
            return "A saved state is already being written. Try again in a moment."
        case .noStorage:
            return "This machine's folder is not available."
        case .corrupt(let reason):
            return "That saved state cannot be restored: \(reason)."
        case .memoryChanged(let haveMB, let needMB):
            return "That saved state needs \(needMB) MB of RAM, but this machine has \(haveMB) MB. Set its memory back in Settings, then restore again."
        case .writeFailed(let reason):
            return "The saved state could not be written: \(reason)"
        }
    }
}

/// Appends little-endian fields without depending on the host's byte order.
struct SnapshotWriter {
    private(set) var data = Data()

    mutating func u8(_ value: UInt8) {
        data.append(value)
    }

    mutating func u16(_ value: UInt16) {
        data.append(UInt8(truncatingIfNeeded: value))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
    }

    mutating func u32(_ value: UInt32) {
        data.append(UInt8(truncatingIfNeeded: value))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
        data.append(UInt8(truncatingIfNeeded: value >> 16))
        data.append(UInt8(truncatingIfNeeded: value >> 24))
    }

    mutating func u64(_ value: UInt64) {
        for shift in stride(from: 0, through: 56, by: 8) {
            data.append(UInt8(truncatingIfNeeded: value >> UInt64(shift)))
        }
    }

    mutating func zeros(_ count: Int) {
        guard count > 0 else { return }
        data.append(contentsOf: [UInt8](repeating: 0, count: count))
    }

    mutating func bytes(_ values: [UInt8]) {
        data.append(contentsOf: values)
    }
}

/// Bounds-checked little-endian reads over a saved state.
struct SnapshotReader {
    let data: Data

    init(_ data: Data) {
        self.data = data
    }

    func u8(_ offset: Int) -> UInt8? {
        guard offset >= 0, offset < data.count else { return nil }
        return data[data.startIndex + offset]
    }

    func u16(_ offset: Int) -> UInt16? {
        guard let low = u8(offset), let high = u8(offset + 1) else { return nil }
        return UInt16(low) | (UInt16(high) << 8)
    }

    func u32(_ offset: Int) -> UInt32? {
        guard let b0 = u8(offset), let b1 = u8(offset + 1),
              let b2 = u8(offset + 2), let b3 = u8(offset + 3) else { return nil }
        return UInt32(b0) | (UInt32(b1) << 8) | (UInt32(b2) << 16) | (UInt32(b3) << 24)
    }

    func u64(_ offset: Int) -> UInt64? {
        guard let low = u32(offset), let high = u32(offset + 4) else { return nil }
        return UInt64(low) | (UInt64(high) << 32)
    }
}
