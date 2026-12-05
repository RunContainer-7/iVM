import Foundation

/// One El Torito boot entry: what the disc says a machine should load at power-on.
struct DiscBootEntry: Equatable {
    var platform: String
    var mediaType: UInt8
    var loadSegment: UInt16
    var sectorCount: UInt16
    var loadLBA: UInt32
    var bootable: Bool
}

/// A file found in the disc's root directory (one level of subdirectories).
struct DiscFile: Equatable {
    var path: String
    var size: Int
}

/// What a disc image turned out to be, described well enough to show a person.
struct DiscInfo: Equatable {
    enum Format: String, Equatable {
        case iso9660
        case raw
    }

    var format: Format
    var volumeLabel: String
    var sectorSize: Int
    var sectorCount: Int
    var files: [DiscFile]
    var bootable: Bool
    var bootEntries: [DiscBootEntry]
    var summary: String
}

/// What the disc's contents say about the machine it wants, before anything
/// runs. El Torito's own platform byte is useless for this: it has no RISC-V
/// id, so RISC-V images usually carry the x86 value.
extension DiscInfo {
    enum ArchitectureHint: Equatable {
        case riscv
        case pc
        case unknown
    }

    var architectureHint: ArchitectureHint {
        let text = ([volumeLabel] + files.map(\.path)).joined(separator: " ").lowercased()
        if text.contains("riscv") || text.contains("rv32") || text.contains("rv64") {
            return .riscv
        }
        if bootEntries.contains(where: { $0.platform == "UEFI" }) { return .pc }
        let pcMarkers = ["isolinux/", "syslinux/", "casper/", "efi/boot/", "boot/grub/", "images/pxeboot/"]
        if files.contains(where: { file in
            let path = file.path.lowercased()
            return pcMarkers.contains(where: { path.hasPrefix($0) }) || path.hasSuffix(".efi")
        }) {
            return .pc
        }
        return .unknown
    }

    /// The one sentence the create sheet shows under the disc.
    var bootNote: String {
        guard bootable else {
            return "No El Torito boot catalog. The guest can read the sectors, but the disc cannot boot."
        }
        switch architectureHint {
        case .riscv:
            return "Looks like RISC-V media. iVM will try it; this engine is RV32IMA, so a 64-bit kernel still will not run."
        case .pc:
            return "PC/EFI boot medium (isolinux, GRUB or UEFI). The engine executes RISC-V, so this disc cannot boot here — it is attached read-only."
        case .unknown:
            return "El Torito cannot name a RISC-V image, so iVM tries it and stops a boot that prints nothing after 30 seconds."
        }
    }

    /// Whether this engine has any business loading the disc's boot image. PC
    /// and EFI media is readable but not executable here, and pretending
    /// otherwise is the "tapped an ISO, nothing happened" experience.
    var canBootEngine: Bool {
        bootable && architectureHint != .pc
    }

    /// The bytes the boot entry would load, for the detail line.
    var bootImageBytes: Int? {
        guard let entry = bootEntries.first(where: { $0.bootable }) else { return nil }
        return max(Int(entry.sectorCount), 1) * 512
    }
}

enum DiscError: LocalizedError {
    case empty
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .empty:
            return "That disc image is empty."
        case .unreadable(let reason):
            return "That disc image could not be read: \(reason)"
        }
    }
}

/// A read-only disc: either an ISO 9660 filesystem (with an optional El Torito
/// boot catalog) or a raw sector image. Parsing is deliberately forgiving —
/// a malformed disc degrades to "fewer files, not bootable" instead of failing
/// the whole import, because a truncated download should still be inspectable.
final class DiscImage {
    static let isoLogicalSector = 2048
    static let rawLogicalSector = 512

    let data: Data
    let info: DiscInfo

    init(data: Data) throws {
        guard !data.isEmpty else { throw DiscError.empty }
        self.data = data
        self.info = DiscImage.looksLikeISO(data)
            ? DiscImage.readISO(data)
            : DiscImage.rawInfo(data)
    }

    convenience init(url: URL) throws {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        if let size = values?.fileSize, size == 0 {
            throw DiscError.empty
        }
        let contents: Data
        do {
            contents = try Data(contentsOf: url, options: [.mappedIfSafe])
        } catch {
            throw DiscError.unreadable(error.localizedDescription)
        }
        try self.init(data: contents)
    }

    /// Reads a disc the user picked. Document-picker URLs are security-scoped,
    /// and reading outside that scope fails silently — which is exactly how the
    /// "boot from this disc" choice once disappeared for every file a user
    /// could actually choose.
    static func probe(url: URL) -> DiscInfo? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return (try? DiscImage(url: url))?.info
    }

    /// A logical sector, zero-padded to the disc's sector size. Out of range is
    /// an empty array rather than a trap: guests read whatever they like.
    func sector(_ lba: Int) -> [UInt8] {
        guard lba >= 0 else { return [] }
        let size = info.sectorSize
        guard size > 0 else { return [] }
        let start = lba * size
        guard start < data.count else { return [] }
        let end = min(start + size, data.count)
        var bytes = [UInt8](data[data.startIndex + start ..< data.startIndex + end])
        if bytes.count < size {
            bytes.append(contentsOf: [UInt8](repeating: 0, count: size - bytes.count))
        }
        return bytes
    }

    /// The bytes El Torito says to load at power-on, if the disc has a boot
    /// catalog. The load RBA is in ISO logical blocks; the sector count is in
    /// El Torito's 512-byte virtual sectors, so the two use different units.
    ///
    /// Nothing here checks that the image is code this CPU can execute: the
    /// machine attempts it and runs the bytes as RISC-V. Foreign code often
    /// stops on a word the decoder rejects, but not reliably — x86 bytes can be
    /// legal RISC-V — which is why the session also caps a foreign disc boot.
    func bootImage() -> (entry: DiscBootEntry, bytes: [UInt8])? {
        guard let entry = info.bootEntries.first(where: { $0.bootable }) else { return nil }
        let start = Int(entry.loadLBA) * DiscImage.isoLogicalSector
        let length = max(Int(entry.sectorCount), 1) * 512
        guard start >= 0, start < data.count, length > 0 else { return nil }

        let end = min(start + length, data.count)
        var bytes = [UInt8](data[data.startIndex + start ..< data.startIndex + end])
        if bytes.count < length {
            bytes.append(contentsOf: [UInt8](repeating: 0, count: length - bytes.count))
        }
        return (entry, bytes)
    }

    static func looksLikeISO(_ data: Data) -> Bool {
        let signatureOffset = 16 * isoLogicalSector + 1
        guard data.count >= signatureOffset + 5 else { return false }
        let start = data.startIndex + signatureOffset
        let signature = [UInt8](data[start ..< start + 5])
        return signature == Array("CD001".utf8)
    }

    // MARK: - Raw discs

    private static func rawInfo(_ data: Data) -> DiscInfo {
        let sectors = max(data.count / rawLogicalSector, 1)
        return DiscInfo(
            format: .raw,
            volumeLabel: rawLabel(data),
            sectorSize: rawLogicalSector,
            sectorCount: sectors,
            files: [],
            bootable: false,
            bootEntries: [],
            summary: "RAW image · \(grouped(sectors)) sectors of 512 bytes"
        )
    }

    private static func rawLabel(_ data: Data) -> String {
        let reader = DiscReader(data)
        guard let text = reader.ascii(0, length: 32) else { return "Untitled disc" }
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: " \u{0}"))
        guard !trimmed.isEmpty, trimmed.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value < 127 }) else {
            return "Untitled disc"
        }
        return trimmed
    }

    // MARK: - ISO 9660

    private static func readISO(_ data: Data) -> DiscInfo {
        let reader = DiscReader(data)
        let pvd = 16 * isoLogicalSector

        let label = volumeLabel(reader, at: pvd)
        var sectors = Int(reader.u32(pvd + 80) ?? 0)
        if sectors <= 0 {
            sectors = max(data.count / isoLogicalSector, 1)
        }

        let files = rootFiles(reader, pvd: pvd)
        let boots = bootEntries(reader)

        return DiscInfo(
            format: .iso9660,
            volumeLabel: label,
            sectorSize: isoLogicalSector,
            sectorCount: sectors,
            files: files,
            bootable: boots.contains { $0.bootable },
            bootEntries: boots,
            summary: summaryText(label: label, sectorCount: sectors, bootEntries: boots)
        )
    }

    private static func volumeLabel(_ reader: DiscReader, at pvd: Int) -> String {
        guard let raw = reader.ascii(pvd + 40, length: 32) else { return "Untitled disc" }
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \u{0}"))
        return trimmed.isEmpty ? "Untitled disc" : trimmed
    }

    private static func summaryText(label: String, sectorCount: Int, bootEntries: [DiscBootEntry]) -> String {
        let sectors = grouped(sectorCount)
        if let boot = bootEntries.first(where: { $0.bootable }) {
            return "ISO 9660 · \"\(label)\" · \(sectors) sectors · bootable (\(boot.platform) El Torito)"
        }
        return "ISO 9660 · \"\(label)\" · \(sectors) sectors · no boot catalog"
    }

    // MARK: - Directories

    private static func rootFiles(_ reader: DiscReader, pvd: Int) -> [DiscFile] {
        // The root directory record starts at byte 156 of the PVD and is 34 bytes.
        guard let extent = reader.u32(pvd + 156 + 2),
              let length = reader.u32(pvd + 156 + 10) else {
            return []
        }
        var files: [DiscFile] = []
        var visited = Set<UInt32>()
        walk(reader, lba: extent, byteCount: Int(length), depth: 0, prefix: "", files: &files, visited: &visited)
        return files.sorted { $0.path < $1.path }
    }

    /// Depth 0 is the root; depth 1 is one level of subdirectories. ISO images
    /// can be deeply nested, but a disc browser that only shows two levels is
    /// honest about what it read and never walks into a loop.
    private static func walk(
        _ reader: DiscReader,
        lba: UInt32,
        byteCount: Int,
        depth: Int,
        prefix: String,
        files: inout [DiscFile],
        visited: inout Set<UInt32>
    ) {
        guard depth <= 1, files.count < 200, visited.insert(lba).inserted else { return }
        guard lba > 0 else { return }

        let start = Int(lba) * isoLogicalSector
        let limit = min(max(byteCount, 0), isoLogicalSector * 64)
        var cursor = 0

        while cursor < limit, files.count < 200 {
            guard let length = reader.byte(start + cursor) else { break }
            if length == 0 {
                // Zero padding runs to the end of the logical sector.
                let next = ((cursor / isoLogicalSector) + 1) * isoLogicalSector
                if next <= cursor { break }
                cursor = next
                continue
            }

            let recordLength = Int(length)
            guard recordLength >= 33,
                  let nameLength = reader.byte(start + cursor + 32),
                  Int(nameLength) <= recordLength - 33,
                  let extent = reader.u32(start + cursor + 2),
                  let size = reader.u32(start + cursor + 10),
                  let flags = reader.byte(start + cursor + 25) else { break }

            let name = entryName(reader, at: start + cursor + 33, length: Int(nameLength))
            let isDirectory = (flags & 0x02) != 0

            if let name = name {
                if isDirectory {
                    if depth == 0 {
                        walk(
                            reader,
                            lba: extent,
                            byteCount: Int(size),
                            depth: depth + 1,
                            prefix: prefix + name + "/",
                            files: &files,
                            visited: &visited
                        )
                    }
                } else {
                    files.append(DiscFile(path: prefix + name, size: Int(size)))
                }
            }

            cursor += recordLength
        }
    }

    /// ISO 9660 names carry a `;1` version suffix and are padded with spaces.
    /// Returns nil for the "." and ".." records, which are not files.
    private static func entryName(_ reader: DiscReader, at offset: Int, length: Int) -> String? {
        guard length > 0, let first = reader.byte(offset) else { return nil }
        if length == 1, first == 0 || first == 1 { return nil }

        guard var name = reader.ascii(offset, length: length) else { return nil }
        if let semicolon = name.firstIndex(of: ";") {
            name = String(name[..<semicolon])
        }
        while name.hasSuffix(".") {
            name.removeLast()
        }
        name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name.unicodeScalars.allSatisfy({ $0.value >= 32 }) else { return nil }
        return name
    }

    // MARK: - El Torito

    private static func bootEntries(_ reader: DiscReader) -> [DiscBootEntry] {
        for index in 17...18 {
            let base = index * isoLogicalSector
            guard reader.byte(base) == 0,
                  let signature = reader.ascii(base + 1, length: 5),
                  signature == "CD001",
                  let system = reader.ascii(base + 7, length: 32),
                  system.hasPrefix("EL TORITO"),
                  let catalogLBA = reader.u32(base + 71) else {
                continue
            }
            return catalog(reader, at: Int(catalogLBA) * isoLogicalSector)
        }
        return []
    }

    /// The boot catalog is a 32-byte validation entry followed by 32-byte
    /// section entries — there is no count field, despite how often parsers
    /// pretend there is one. The list ends at the first entry that is not
    /// marked bootable.
    ///
    /// El Torito stores its numbers little-endian, like the rest of ISO 9660.
    private static func catalog(_ reader: DiscReader, at offset: Int) -> [DiscBootEntry] {
        guard offset > 0,
              reader.byte(offset) == 0x01,
              reader.byte(offset + 30) == 0x55,
              reader.byte(offset + 31) == 0xAA,
              let platformByte = reader.byte(offset + 1) else {
            return []
        }

        let platform = platformName(platformByte)
        var result: [DiscBootEntry] = []
        var cursor = offset + 32

        for _ in 0..<16 {
            guard let indicator = reader.byte(cursor), indicator == 0x88,
                  let media = reader.byte(cursor + 1),
                  let segment = reader.u16(cursor + 2),
                  let sectors = reader.u16(cursor + 6),
                  let load = reader.u32(cursor + 8) else {
                break
            }
            result.append(
                DiscBootEntry(
                    platform: platform,
                    mediaType: media,
                    loadSegment: segment,
                    sectorCount: sectors,
                    loadLBA: load,
                    bootable: true
                )
            )
            cursor += 32
        }
        return result
    }

    private static func platformName(_ id: UInt8) -> String {
        switch id {
        case 0x00: return "x86"
        case 0x01: return "PowerPC"
        case 0x02: return "Mac"
        case 0xEF: return "UEFI"
        default: return "unknown(\(id))"
        }
    }

    // MARK: - Formatting

    private static func grouped(_ value: Int) -> String {
        let digits = String(max(value, 0))
        var output = ""
        for (index, character) in digits.enumerated() {
            if index > 0, (digits.count - index) % 3 == 0 {
                output.append(",")
            }
            output.append(character)
        }
        return output
    }
}

/// Bounds-checked little-endian reads over a `Data` without copying it.
private struct DiscReader {
    let data: Data

    init(_ data: Data) {
        self.data = data
    }

    var count: Int { data.count }

    func byte(_ offset: Int) -> UInt8? {
        guard offset >= 0, offset < data.count else { return nil }
        return data[data.startIndex + offset]
    }

    func u16(_ offset: Int) -> UInt16? {
        guard let low = byte(offset), let high = byte(offset + 1) else { return nil }
        return UInt16(low) | (UInt16(high) << 8)
    }

    func u32(_ offset: Int) -> UInt32? {
        guard let b0 = byte(offset),
              let b1 = byte(offset + 1),
              let b2 = byte(offset + 2),
              let b3 = byte(offset + 3) else {
            return nil
        }
        return UInt32(b0) | (UInt32(b1) << 8) | (UInt32(b2) << 16) | (UInt32(b3) << 24)
    }

    /// ASCII/UTF-8 up to the first NUL, or nil when the range is out of bounds.
    func ascii(_ offset: Int, length: Int) -> String? {
        guard offset >= 0, length >= 0, offset + length <= data.count else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(length)
        for index in 0..<length {
            guard let value = byte(offset + index) else { break }
            if value == 0 { break }
            bytes.append(value)
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
