import Foundation

/// Turns the file someone picked into the flat image iVM boots: bytes loaded
/// at `0x8000_0000`, with the program counter starting there.
///
/// Raw `.bin` files are already flat. ELF32 RISC-V executables are what most
/// hobby kernels actually build, so their `PT_LOAD` segments are flattened
/// here instead of making every OS add an `objcopy` step. Only a fixed
/// executable linked at the RAM base is accepted: iVM has no dynamic loader,
/// no MMU and no way to honour a different entry point.
enum BootImage {
    /// One owner for the address both the loader and the CPU call home.
    static let ramBase = RV32Machine.ramBase
    static let maximumBytes = 64 * 1024 * 1024

    /// Rejects an image the selected RAM cannot hold. Import and session start
    /// both use this, so lowering RAM later cannot silently truncate a kernel.
    static func validateFit(imageBytes: Int, ramBytes: Int) throws {
        guard imageBytes <= ramBytes else {
            throw BootImageError.largerThanRAM(
                imageMB: (imageBytes + 1024 * 1024 - 1) / (1024 * 1024),
                ramMB: max(1, ramBytes / (1024 * 1024))
            )
        }
    }

    static func flatImage(from data: Data) throws -> [UInt8] {
        guard !data.isEmpty else { throw BootImageError.empty }

        let start = data.startIndex
        if data.count >= 4, data[start] == 0x7F, data[start + 1] == 0x45,
           data[start + 2] == 0x4C, data[start + 3] == 0x46 {
            return try flattenELF(data)
        }
        guard data.count <= maximumBytes else { throw BootImageError.tooLarge }
        return [UInt8](data)
    }

    /// The same import for an image already in memory. A flat image is
    /// returned as the same array instead of being copied through `Data`, so
    /// Start does not hold two full copies of a large boot image.
    static func flatImage(from bytes: [UInt8]) throws -> [UInt8] {
        guard !bytes.isEmpty else { throw BootImageError.empty }
        if bytes.count >= 4, bytes[0] == 0x7F, bytes[1] == 0x45,
           bytes[2] == 0x4C, bytes[3] == 0x46 {
            return try flattenELF(Data(bytes))
        }
        guard bytes.count <= maximumBytes else { throw BootImageError.tooLarge }
        return bytes
    }

    // MARK: - ELF32

    private static func flattenELF(_ data: Data) throws -> [UInt8] {
        let reader = ELFReader(data)
        guard data.count >= 52,
              reader.u8(4) == 1,       // ELFCLASS32
              reader.u8(5) == 1,       // ELFDATA2LSB
              reader.u8(6) == 1 else { // EV_CURRENT
            throw BootImageError.elf("this is not a little-endian 32-bit ELF file")
        }

        let type = reader.u16(16) ?? 0
        guard type == 2 else {
            throw BootImageError.elf(type == 3
                ? "it is a position-independent executable (PIE). Link it as a fixed executable at 0x8000_0000."
                : "it is not an executable ELF (type \(type)); link it with -nostdlib -static.")
        }

        let machine = reader.u16(18) ?? 0
        guard machine == 243 else {
            throw BootImageError.elf("it is built for machine \(machine), not RISC-V (243). iVM executes RV32IMA only.")
        }

        let flags = reader.u32(36) ?? 0
        guard flags & 0x1 == 0 else {
            throw BootImageError.elf("it uses compressed instructions (RVC). Build with -march=rv32ima; iVM decodes 32-bit RV32IMA only.")
        }
        guard flags & 0x8 == 0 else {
            throw BootImageError.elf("it targets RV32E. Build with -march=rv32ima -mabi=ilp32.")
        }
        guard flags & 0x6 == 0 else {
            throw BootImageError.elf("it uses a hardware floating-point ABI. Build with -march=rv32ima -mabi=ilp32 (soft float).")
        }

        let entry = reader.u32(24) ?? 0
        guard entry == ramBase else {
            throw BootImageError.elf(String(
                format: "its entry point is 0x%08X, but iVM starts at 0x%08X. Link it at 0x8000_0000.",
                entry, ramBase
            ))
        }

        let programOffset = Int(reader.u32(28) ?? 0)
        let programEntrySize = Int(reader.u16(42) ?? 0)
        let programCount = Int(reader.u16(44) ?? 0)
        guard programOffset > 0, programEntrySize >= 32, programCount > 0, programCount <= 64 else {
            throw BootImageError.elf("it has no usable program headers")
        }
        guard programOffset + programEntrySize * programCount <= data.count else {
            throw BootImageError.elf("its program headers point outside the file")
        }

        struct Segment {
            var offset: Int
            var address: UInt32
            var fileBytes: Int
            var memoryBytes: Int
        }

        var segments: [Segment] = []
        for index in 0..<programCount {
            let base = programOffset + index * programEntrySize
            guard reader.u32(base) == 1 else { continue } // PT_LOAD
            let offset = Int(reader.u32(base + 4) ?? 0)
            let address = reader.u32(base + 8) ?? 0
            let fileBytes = Int(reader.u32(base + 16) ?? 0)
            let memoryBytes = Int(reader.u32(base + 20) ?? 0)

            guard fileBytes <= memoryBytes else {
                throw BootImageError.elf("a segment is larger on disk than in memory")
            }
            guard address >= ramBase else {
                throw BootImageError.elf(String(
                    format: "a segment starts at 0x%08X, below the RAM base 0x%08X.",
                    address, ramBase
                ))
            }
            let end = UInt64(address) + UInt64(memoryBytes)
            guard end <= UInt64(ramBase) + UInt64(maximumBytes) else {
                throw BootImageError.elf("a segment runs past the 64 MB boot image limit")
            }
            guard offset >= 0, fileBytes >= 0, offset + fileBytes <= data.count else {
                throw BootImageError.elf("a segment points outside the file")
            }
            guard memoryBytes > 0 else { continue }
            segments.append(Segment(offset: offset, address: address, fileBytes: fileBytes, memoryBytes: memoryBytes))
        }

        guard segments.contains(where: {
            $0.address <= ramBase && UInt64($0.address) + UInt64($0.fileBytes) >= UInt64(ramBase) + 4
        }) else {
            throw BootImageError.elf("it has no file bytes at the entry point 0x8000_0000. The first instruction must be loaded there.")
        }

        guard let highest = segments.map({ UInt64($0.address) + UInt64($0.memoryBytes) }).max(),
              highest > UInt64(ramBase) else {
            throw BootImageError.elf("it has no loadable data")
        }

        let size = Int(highest - UInt64(ramBase))
        guard size <= maximumBytes else { throw BootImageError.tooLarge }
        var image = [UInt8](repeating: 0, count: size)

        for segment in segments {
            let destination = Int(segment.address - ramBase)
            let start = data.startIndex + segment.offset
            let bytes = [UInt8](data[start ..< start + segment.fileBytes])
            image.replaceSubrange(destination ..< destination + segment.fileBytes, with: bytes)
        }
        return image
    }
}

enum BootImageError: LocalizedError {
    case empty
    case tooLarge
    case elf(String)
    case largerThanRAM(imageMB: Int, ramMB: Int)

    var errorDescription: String? {
        switch self {
        case .empty:
            return "That file is empty."
        case .tooLarge:
            return "That image is larger than 64 MB."
        case .elf(let reason):
            return "That ELF cannot boot here: \(reason)"
        case .largerThanRAM(let imageMB, let ramMB):
            return "That image needs \(imageMB) MB but this machine has \(ramMB) MB of RAM. Give the machine more memory and try again."
        }
    }
}

/// Bounds-checked little-endian reads over the file bytes.
private struct ELFReader {
    let data: Data

    init(_ data: Data) { self.data = data }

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
}
