import Foundation

/// One El Torito boot entry: what the disc says a machine should load at power-on.
struct DiscBootEntry: Equatable {
    var platform: String
    var mediaType: UInt8
    var loadSegment: UInt16
    var sectorCount: UInt16
    var loadLBA: UInt32
    var bootable: Bool
    /// The section header's ID for a section entry; nil for the default entry.
    var section: String? = nil

    /// El Torito media types, in the words a person can check against a
    /// builder's flags (no emulation is what `-no-emul-boot` writes).
    var mediaName: String {
        switch mediaType {
        case 0: return "no emulation"
        case 1: return "1.2 MB floppy"
        case 2: return "1.44 MB floppy"
        case 3: return "2.88 MB floppy"
        case 4: return "hard disk"
        default: return "media \(mediaType)"
        }
    }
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

    /// What the chosen bootable entry actually points at. An ISO whose El
    /// Torito image is the kernel ELF is common for hobby systems, and it is
    /// the one case where the catalog can name this engine's architecture
    /// without guessing from file names.
    enum BootImageKind: Equatable {
        case elf32RISCVCandidate
        case otherELF
        case flat
    }

    var format: Format
    var volumeLabel: String
    var sectorSize: Int
    var sectorCount: Int
    var files: [DiscFile]
    var bootable: Bool
    var bootEntries: [DiscBootEntry]
    var summary: String
    var bootImageKind: BootImageKind? = nil
    /// What the boot image's own header says it is, read from its bytes. This
    /// is stronger than the file names: a Windows ISO's boot image is a PE/COFF
    /// binary, and no amount of label guessing changes that.
    var bootArchitecture: BootArchitecture? = nil
    /// Index into `bootEntries` of the entry the loader will follow.
    var preferredBootIndex: Int? = nil
    /// Bytes the chosen entry can actually load; nil when it points past the
    /// end of the disc or names an ELF the file does not contain.
    var bootImageBytes: Int? = nil

    /// The entry the loader follows: an ELF32 RISC-V image, a section labelled
    /// RISC-V, or the first bootable entry, which is what a BIOS would use.
    var preferredBootEntry: DiscBootEntry? {
        guard let index = preferredBootIndex, bootEntries.indices.contains(index) else { return nil }
        return bootEntries[index]
    }
}

/// What the disc's contents say about the machine it wants, before anything
/// runs. El Torito's own platform byte is useless for this: it has no RISC-V
/// id, so RISC-V images usually carry the x86 value.
extension DiscInfo {
    /// The architecture of the El Torito image, from the image itself.
    enum BootArchitecture: Equatable {
        case riscv32
        case riscv64
        case x86
        case x86_64
        case aarch64
        case uefi
        case otherELF(UInt16)
        case flat

        var title: String {
            switch self {
            case .riscv32: return "RV32"
            case .riscv64: return "RV64"
            case .x86: return "x86"
            case .x86_64: return "x86-64"
            case .aarch64: return "ARM64"
            case .uefi: return "UEFI"
            case .otherELF(let machine): return "ELF machine \(machine)"
            case .flat: return "flat code"
            }
        }

        /// True when this engine's RV32IMA CPU cannot execute the image.
        /// Flat code is not proven either way, so it is attempted and capped by
        /// the session's quiet limit.
        var isForeign: Bool {
            switch self {
            case .riscv32, .flat: return false
            default: return true
            }
        }

        /// The CPU a PC installer expects, for the verdict sentence.
        var needsCPU: String {
            switch self {
            case .riscv32: return "RISC-V 32"
            case .riscv64: return "RISC-V 64"
            case .x86: return "an x86 CPU"
            case .x86_64: return "an x86-64 CPU"
            case .aarch64: return "an ARM64 CPU"
            case .uefi: return "a UEFI-capable PC"
            case .otherELF(let machine): return "an ELF machine \(machine) CPU"
            case .flat: return "this CPU"
            }
        }
    }

    /// What kind of system the medium holds, as far as the files can say.
    /// El Torito has no architecture field beyond x86/PowerPC/Mac/UEFI, so the
    /// boot image header is read first and the volume label and files decide
    /// the rest. It exists so a Windows installer can be told the truth before
    /// the user waits for a boot that cannot happen.
    enum GuestMedia: Equatable {
        case riscv32
        case windows
        case linux
        case pc
        case unknown

        var title: String {
            switch self {
            case .riscv32: return "RISC-V"
            case .windows: return "Windows · x86-64"
            case .linux: return "Desktop Linux"
            case .pc: return "PC/EFI"
            case .unknown: return "Unknown"
            }
        }
    }

    var guestMedia: GuestMedia {
        // A real RV32 ELF boot image outranks every filename: grub-mkrescue and
        // friends add an EFI directory to any disc, including a RISC-V one.
        if bootImageKind == .elf32RISCVCandidate { return .riscv32 }

        let paths = files.map { $0.path.lowercased() }
        let label = volumeLabel.lowercased()
        let text = ([label] + paths).joined(separator: " ")

        let windowsMarkers = [
            "sources/install.wim", "sources/install.esd", "sources/boot.wim",
            "bootmgr", "sources/setup.exe", "efi/microsoft/", "support/logging/",
        ]
        let looksLikeWindows = windowsMarkers.contains(where: { text.contains($0) })
            || label.hasPrefix("cccoma")
            || label.hasPrefix("win")
            || label.contains("x64fre")
            || label.hasPrefix("esd-")

        let linuxMarkers = [
            "casper/", "isolinux/", "live/", "images/pxeboot/", "boot/grub/",
            "arch/", "pool/main/", "md5sum.txt", ".disk/", "vmlinuz", "initrd",
        ]
        let looksLikeLinux = linuxMarkers.contains(where: { text.contains($0) })
            || ["ubuntu", "debian", "fedora", "linux", "mint", "kali", "opensuse", "centos", "alma", "rocky", "manjaro"].contains(where: { label.contains($0) })

        // The boot image's header is the strongest evidence. It can say the
        // CPU before any file name is considered.
        if let architecture = bootArchitecture {
            switch architecture {
            case .riscv32:
                return .riscv32
            case .riscv64, .otherELF:
                return .pc
            case .x86, .x86_64, .aarch64, .uefi:
                if looksLikeWindows { return .windows }
                if looksLikeLinux { return .linux }
                return .pc
            case .flat:
                break
            }
        }

        if text.contains("riscv") || text.contains("rv32") || text.contains("rv64") {
            return .riscv32
        }
        if let section = preferredBootEntry?.section?.lowercased(),
           section.contains("risc") || section.contains("rv32") || section.contains("rv64") {
            return .riscv32
        }

        if looksLikeWindows { return .windows }
        if looksLikeLinux { return .linux }

        if preferredBootEntry?.platform == "UEFI"
            || bootEntries.contains(where: { $0.platform == "UEFI" })
            || paths.contains(where: { $0.hasSuffix(".efi") }) {
            return .pc
        }
        if let platform = preferredBootEntry?.platform, platform != "x86" {
            return .pc
        }
        return .unknown
    }

    /// True when the medium is for a CPU this engine is not.
    var isForeignToThisEngine: Bool {
        if let architecture = bootArchitecture, architecture.isForeign { return true }
        switch guestMedia {
        case .windows, .linux, .pc: return true
        case .riscv32, .unknown: return false
        }
    }

    /// Whether Start may run the disc's boot image. A loadable entry is not
    /// enough: a PE/COFF Windows image is loadable and still cannot execute.
    ///
    /// Flat code has no header to read. When the medium is identified as
    /// Windows or desktop Linux, that flat image is the installer's BIOS stub
    /// or floppy-emulation image, not RV32 code, so it is refused too. A flat
    /// image on an unidentified or PC-labelled disc is still attempted, which
    /// preserves the RV32-on-a-PC-looking-disc case and keeps the quiet limit
    /// as the backstop.
    var bootsOnThisEngine: Bool {
        guard canBootEngine else { return false }
        if bootArchitecture?.isForeign == true { return false }
        if bootArchitecture == .flat,
           guestMedia == .windows || guestMedia == .linux {
            return false
        }
        return true
    }

    /// The sentence that has to be true whether it is convenient or not.
    var compatibilityNote: String {
        guard bootable else {
            return "No El Torito boot catalog. The guest can read the sectors, but the disc cannot boot."
        }
        guard canBootEngine else {
            return "The boot entry points outside the disc, or its ELF is truncated, so the image cannot be loaded."
        }
        if let architecture = bootArchitecture {
            switch architecture {
            case .x86, .x86_64:
                return "Its El Torito image is x86 code. Windows and desktop Linux installers need \(architecture.needsCPU) plus BIOS or UEFI firmware; this build's engine is RV32IMA, so those bytes are read but never executed. UTM boots them because it bundles QEMU's x86-64 emulator and UEFI firmware. To drive a real Windows PC, use Teleoperate."
            case .uefi:
                return "Its boot image is a UEFI application (PE32+ subsystem 10). UEFI firmware and the PC CPU it targets are not part of this engine, so the disc can be read but not booted. Use Teleoperate to drive a real PC."
            case .aarch64:
                return "Its boot image is ARM64 code. This engine is RV32IMA, so the image loads and is not executed. UTM boots ARM64 media by bundling QEMU's ARM64 engine."
            case .riscv64:
                return "Its boot image is 64-bit RISC-V. This engine is RV32IMA — 32-bit, machine mode, no MMU — so a 64-bit kernel cannot start here."
            case .otherELF(let machine):
                return "Its boot image is ELF code for machine \(machine), not RISC-V (243). This engine executes RV32IMA only."
            case .riscv32:
                return "Its El Torito image is an ELF32 RISC-V executable: iVM flattens it and starts it at 0x8000_0000."
            case .flat:
                // No header to read: judge it by the catalogue and the files,
                // exactly as before, and let the session's quiet limit catch
                // a boot that cannot work.
                break
            }
        }
        switch guestMedia {
        case .riscv32:
            if bootImageKind == .elf32RISCVCandidate {
                return "Its El Torito image is an ELF32 RISC-V executable: iVM flattens it and starts it at 0x8000_0000."
            }
            return "Looks like RISC-V media from its name or section, but the catalog cannot prove the width or privilege level. iVM will try it; this engine is RV32IMA, so a 64-bit or supervisor-mode kernel will still not run."
        case .windows:
            return "Windows install media: x86-64/UEFI code. This engine is RV32IMA, so Windows cannot boot here — the disc can be read, but the CPU it needs is not the CPU this app has. UTM boots Windows only because it bundles QEMU's x86-64 emulator and UEFI firmware. To drive a real Windows PC, use Teleoperate."
        case .linux:
            return "Desktop Linux media, built for a PC (usually x86-64). It needs that CPU's engine; iVM's is RISC-V, so it cannot boot here."
        case .pc:
            return "PC/EFI boot image. Its code is not RISC-V, so it will load and stop."
        case .unknown:
            return "El Torito cannot name the architecture, so iVM tries it and stops a boot that prints nothing after 30 seconds."
        }
    }

    /// Every disc with a bootable catalog entry whose image is actually on the
    /// disc is offered. The catalog cannot name RISC-V, so refusing PC-looking
    /// media would also refuse a flat RV32 image that merely carries an EFI
    /// directory. The session attempts it, warns, and stops a boot that prints
    /// nothing.
    var canBootEngine: Bool {
        bootable && preferredBootEntry != nil && bootImageBytes != nil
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
        guard let entry = preferredBootEntry(), let length = info.bootImageBytes else { return nil }
        let start = Int(entry.loadLBA) * DiscImage.isoLogicalSector
        guard start > 0, start + length <= data.count else { return nil }
        return (entry, [UInt8](data[data.startIndex + start ..< data.startIndex + start + length]))
    }

    /// The bytes an entry would load: the catalog's sector count, extended to
    /// the length an ELF's program headers need. Nil when that range does not
    /// fit on the disc — a truncated kernel must be refused, not zero-filled
    /// and started as if it were complete.
    private static func loadableBytes(_ reader: DiscReader, entry: DiscBootEntry) -> Int? {
        let start = Int(entry.loadLBA) * isoLogicalSector
        guard start > 0, start < reader.count else { return nil }
        var length = max(Int(entry.sectorCount), 1) * 512
        if let needed = elfFileLength(reader, at: start) {
            length = max(length, needed)
        }
        length = min(length, BootImage.maximumBytes)
        guard length > 0, start + length <= reader.count else { return nil }
        return length
    }

    /// The file length the ELF program headers need. Section headers after the
    /// segments are irrelevant to booting, so this is usually smaller than the
    /// file on disc and never larger than the segments it must contain.
    private static func elfFileLength(_ reader: DiscReader, at start: Int) -> Int? {
        guard reader.byte(start) == 0x7F,
              reader.byte(start + 1) == 0x45,
              reader.byte(start + 2) == 0x4C,
              reader.byte(start + 3) == 0x46,
              reader.byte(start + 4) == 1, // ELFCLASS32
              reader.byte(start + 5) == 1, // little-endian
              let programOffset = reader.u32(start + 28),
              let entrySize = reader.u16(start + 42),
              let count = reader.u16(start + 44),
              entrySize >= 32, count > 0, count <= 64 else {
            return nil
        }

        var end = 52
        for index in 0..<Int(count) {
            let base = start + Int(programOffset) + index * Int(entrySize)
            guard reader.u32(base) == 1, // PT_LOAD
                  let offset = reader.u32(base + 4),
                  let fileBytes = reader.u32(base + 16),
                  fileBytes > 0 else {
                continue
            }
            end = max(end, Int(offset) + Int(fileBytes))
        }
        return end
    }

    /// The entry the loader follows. The parser stores the choice — and only
    /// chooses entries that are loadable — so the detail line and the CPU
    /// cannot disagree about it.
    private func preferredBootEntry() -> DiscBootEntry? {
        info.preferredBootEntry
    }

    /// A disc can offer several entries: an x86 default plus a RISC-V section
    /// entry is what a multi-platform build produces. Prefer, in order: an
    /// image that is actually RV32 ELF; a section whose ID names RISC-V, since
    /// El Torito's platform byte cannot; flat code over another architecture's
    /// ELF; then the first bootable entry, which is what a BIOS would do.
    private static func preferredEntryIndex(_ reader: DiscReader, entries: [DiscBootEntry]) -> Int? {
        // A bootable entry that points past the end of the file is not an
        // option. Filtering before ranking means one bad entry cannot refuse a
        // disc that also offers a loadable one.
        let bootable = entries.indices.filter { index in
            entries[index].bootable && loadableBytes(reader, entry: entries[index]) != nil
        }
        guard !bootable.isEmpty else { return nil }
        if let elf = bootable.first(where: { imageKind(reader, entry: entries[$0]) == .elf32RISCVCandidate }) {
            return elf
        }
        if let named = bootable.first(where: { index in
            guard let section = entries[index].section?.lowercased() else { return false }
            return section.contains("risc") || section.contains("rv32") || section.contains("rv64")
        }) {
            return named
        }
        if let flat = bootable.first(where: { imageKind(reader, entry: entries[$0]) == .flat }) {
            return flat
        }
        return bootable.first
    }

    /// What the boot image's header says it is. ELF and PE/COFF both carry a
    /// machine field; a bare sector has neither, so it stays `.flat` and is
    /// attempted rather than guessed at.
    private static func architecture(_ reader: DiscReader, entry: DiscBootEntry) -> DiscInfo.BootArchitecture? {
        let start = Int(entry.loadLBA) * isoLogicalSector
        guard start >= 0, start < reader.count else { return nil }

        if reader.byte(start) == 0x7F,
           reader.byte(start + 1) == 0x45,
           reader.byte(start + 2) == 0x4C,
           reader.byte(start + 3) == 0x46 {
            let is64 = reader.byte(start + 4) == 2
            let machine = reader.u16(start + 18) ?? 0
            switch machine {
            case 243: return is64 ? .riscv64 : .riscv32
            case 3: return .x86
            case 62: return .x86_64
            case 183: return .aarch64
            default: return .otherELF(machine)
            }
        }

        if let pe = peArchitecture(reader, at: start) {
            return pe
        }
        return .flat
    }

    /// A PE/COFF image: MZ header, e_lfanew at 0x3C, then the PE signature.
    /// `Subsystem == 10` is an EFI application, which is what a Windows or
    /// Linux UEFI ISO boots.
    private static func peArchitecture(_ reader: DiscReader, at base: Int) -> DiscInfo.BootArchitecture? {
        guard reader.byte(base) == 0x4D, reader.byte(base + 1) == 0x5A,
              let peOffset = reader.u32(base + 0x3C).map(Int.init),
              peOffset > 0, peOffset < 4096 else { return nil }
        let pe = base + peOffset
        guard reader.byte(pe) == 0x50, reader.byte(pe + 1) == 0x45,
              reader.byte(pe + 2) == 0, reader.byte(pe + 3) == 0,
              let machine = reader.u16(pe + 4) else { return nil }
        let subsystem = reader.u16(pe + 24 + 68) ?? 0
        if subsystem == 10 { return .uefi }
        switch machine {
        case 0x014C: return .x86
        case 0x8664: return .x86_64
        case 0xAA64: return .aarch64
        default: return .otherELF(machine)
        }
    }

    /// Whether one entry starts with an ELF, and whether that ELF is the one
    /// architecture this engine executes.
    private static func imageKind(_ reader: DiscReader, entry: DiscBootEntry) -> DiscInfo.BootImageKind? {
        let start = Int(entry.loadLBA) * isoLogicalSector
        guard start >= 0, start < reader.count else { return nil }
        guard reader.byte(start) == 0x7F,
              reader.byte(start + 1) == 0x45,
              reader.byte(start + 2) == 0x4C,
              reader.byte(start + 3) == 0x46 else {
            return .flat
        }
        guard reader.byte(start + 4) == 1,
              reader.byte(start + 5) == 1,
              reader.u16(start + 16) == 2,   // ET_EXEC
              reader.u16(start + 18) == 243 else { // EM_RISCV
            return .otherELF
        }
        return .elf32RISCVCandidate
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
        let preferred = preferredEntryIndex(reader, entries: boots)

        return DiscInfo(
            format: .iso9660,
            volumeLabel: label,
            sectorSize: isoLogicalSector,
            sectorCount: sectors,
            files: files,
            bootable: boots.contains { $0.bootable },
            bootEntries: boots,
            summary: summaryText(label: label, sectorCount: sectors, bootEntry: preferred.map { boots[$0] }),
            bootImageKind: preferred.flatMap { imageKind(reader, entry: boots[$0]) },
            bootArchitecture: preferred.flatMap { architecture(reader, entry: boots[$0]) },
            preferredBootIndex: preferred,
            bootImageBytes: preferred.flatMap { loadableBytes(reader, entry: boots[$0]) }
        )
    }

    private static func volumeLabel(_ reader: DiscReader, at pvd: Int) -> String {
        guard let raw = reader.ascii(pvd + 40, length: 32) else { return "Untitled disc" }
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \u{0}"))
        return trimmed.isEmpty ? "Untitled disc" : trimmed
    }

    private static func summaryText(label: String, sectorCount: Int, bootEntry: DiscBootEntry?) -> String {
        let sectors = grouped(sectorCount)
        if let boot = bootEntry {
            let section = boot.section.map { " · \($0) section" } ?? ""
            return "ISO 9660 · \"\(label)\" · \(sectors) sectors · bootable (\(boot.platform) El Torito\(section))"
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

    /// The boot catalog is a 32-byte validation entry, a 32-byte initial/
    /// default entry, then optional section headers (0x90/0x91), each followed
    /// by the number of 32-byte section entries it declares. There is no count
    /// field for the first two, despite how often parsers pretend there is.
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

        let defaultPlatform = platformName(platformByte)
        var result: [DiscBootEntry] = []
        var cursor = offset + 32

        // The initial/default entry is always present. It can be marked not
        // bootable when the disc only offers section entries.
        if let entry = bootEntry(reader, at: cursor, platform: defaultPlatform) {
            result.append(entry)
        }
        cursor += 32

        for _ in 0..<16 {
            guard let indicator = reader.byte(cursor), indicator == 0x90 || indicator == 0x91,
                  let platform = reader.byte(cursor + 1),
                  let count = reader.u16(cursor + 2) else {
                break
            }
            let section = reader.ascii(cursor + 4, length: 28)?
                .trimmingCharacters(in: CharacterSet(charactersIn: " \u{0}")) ?? ""
            let entryPlatform = platformName(platform)
            cursor += 32
            for _ in 0..<min(Int(count), 32) {
                guard let entry = bootEntry(reader, at: cursor, platform: entryPlatform) else {
                    break
                }
                var named = entry
                named.section = section.isEmpty ? nil : section
                result.append(named)
                // Bit 5 says a Section Entry Extension follows this entry; the
                // next record's 0x44 indicator proves it is really there.
                let next = cursor + 32
                let hasExtension = (reader.byte(cursor + 1) ?? 0) & 0x20 != 0
                    && reader.byte(next) == 0x44
                cursor = hasExtension ? next + 32 : next
            }
            if indicator == 0x91 { break }
        }
        return result
    }

    /// One 32-byte initial/default or section entry. A boot indicator of 0x00
    /// is a real entry that says "not bootable", not the end of the catalog.
    private static func bootEntry(_ reader: DiscReader, at offset: Int, platform: String) -> DiscBootEntry? {
        guard let indicator = reader.byte(offset), indicator == 0x88 || indicator == 0x00,
              let media = reader.byte(offset + 1),
              let segment = reader.u16(offset + 2),
              let sectors = reader.u16(offset + 6),
              let load = reader.u32(offset + 8) else {
            return nil
        }
        return DiscBootEntry(
            platform: platform,
            mediaType: media & 0x0F,
            loadSegment: segment,
            sectorCount: sectors,
            loadLBA: load,
            // An LBA of 0 points at the ISO header, not at a boot image.
            bootable: indicator == 0x88 && load > 0
        )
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
