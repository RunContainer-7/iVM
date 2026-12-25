import Combine
import Foundation

/// The boot media for the x86 engine test: one installer ISO and one writable
/// raw disk in `Documents/qemu-spike/`.
///
/// Both files have fixed names without commas. QEMU reads `-drive file=…` as a
/// comma-separated option list, so the path it is handed must not contain one.
/// A picked file is copied or moved to that fixed name; its original name is
/// kept only for the screen.
final class QEMUSpikeMedia: ObservableObject {
    enum DiskSize: Int64, CaseIterable, Identifiable {
        case mb512 = 536_870_912
        case gb2 = 2_147_483_648
        case gb4 = 4_294_967_296

        var id: Int64 { rawValue }

        var label: String {
            switch self {
            case .mb512: return "512 MB"
            case .gb2: return "2 GB"
            case .gb4: return "4 GB"
            }
        }
    }

    enum MediaError: LocalizedError {
        case noSpace(needed: Int64, available: Int64)
        case createFailed(String)
        case firmwareStoreFailed(String)

        var errorDescription: String? {
            switch self {
            case .noSpace(let needed, let available):
                return "This needs \(QEMUSpikeMedia.byteText(needed)), but the phone has only \(QEMUSpikeMedia.byteText(available)) free."
            case .createFailed(let why):
                return "The disk could not be created: \(why)"
            case .firmwareStoreFailed(let why):
                return "The UEFI settings file could not be made: \(why)"
            }
        }
    }

    static let shared = QEMUSpikeMedia()

    /// `Documents/qemu-spike`, a folder beside the two QEMU log files.
    static var defaultDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("qemu-spike", isDirectory: true)
    }

    private static let isoNameKey = "qemuSpike.installerName"
    private static let firmwareKey = "qemuSpike.firmware"

    /// The bundled edk2 variable template that becomes `efivars.fd` on first
    /// use. Device builds copy it into the app's `qemu` folder.
    static var bundledVarsTemplate: URL {
        Bundle.main.bundleURL.appendingPathComponent("qemu/edk2-i386-vars.fd")
    }

    let directory: URL
    let isoURL: URL
    let diskURL: URL
    /// The writable UEFI settings file (QEMU pflash unit 1). Its fixed name
    /// has no comma, for the same reason as the ISO and the disk.
    let varsURL: URL
    let varsTemplate: URL

    /// UEFI or SeaBIOS. Remembered between visits; UEFI is the default.
    @Published var firmware: QEMUFirmware {
        didSet { defaults.set(firmware.rawValue, forKey: Self.firmwareKey) }
    }
    @Published private(set) var isoName: String?
    @Published private(set) var isoBytes: Int64 = 0
    @Published private(set) var diskBytes: Int64 = 0
    @Published private(set) var isBusy = false
    @Published var errorMessage: String?

    private let defaults: UserDefaults
    private let capacity: (URL) -> Int64?

    init(
        directory: URL = QEMUSpikeMedia.defaultDirectory,
        defaults: UserDefaults = .standard,
        availableCapacity: @escaping (URL) -> Int64? = QEMUSpikeMedia.volumeCapacity,
        varsTemplate: URL = QEMUSpikeMedia.bundledVarsTemplate
    ) {
        self.directory = directory
        self.isoURL = directory.appendingPathComponent("installer.iso")
        self.diskURL = directory.appendingPathComponent("disk.img")
        self.varsURL = directory.appendingPathComponent("efivars.fd")
        self.varsTemplate = varsTemplate
        self.defaults = defaults
        self.capacity = availableCapacity
        self.firmware = defaults.string(forKey: Self.firmwareKey)
            .flatMap(QEMUFirmware.init(rawValue:)) ?? .uefi
        // Make the folder now: the free-space query reads the volume of an
        // existing path, and the first visit should already show free space.
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        refresh()
    }

    // MARK: - What is attached

    var hasISO: Bool { isoBytes > 0 }
    var hasDisk: Bool { diskBytes > 0 }

    /// The files QEMU gets, or nil when the medium is not attached. Only
    /// files that are on disk right now are handed to the engine.
    var attachedISOURL: URL? { hasISO ? isoURL : nil }
    var attachedDiskURL: URL? { hasDisk ? diskURL : nil }

    var isoDisplayName: String { isoName ?? "Installer ISO" }

    /// A short line for the screen: what QEMU starts with.
    var summary: String {
        var parts: [String] = []
        if hasISO { parts.append("CD \(isoDisplayName)") }
        if hasDisk { parts.append("disk \(Self.byteText(diskBytes))") }
        let media = parts.isEmpty ? "No media attached" : parts.joined(separator: " · ")
        return "\(media) · \(firmware.label)"
    }

    /// Reads the folder again: sizes, the stored ISO name, and whether each
    /// medium is really there.
    func refresh() {
        isoBytes = Self.fileSize(at: isoURL) ?? 0
        diskBytes = Self.fileSize(at: diskURL) ?? 0
        if isoBytes > 0 {
            let stored = defaults.string(forKey: Self.isoNameKey)
            isoName = (stored?.isEmpty == false) ? stored : isoURL.lastPathComponent
        } else {
            isoName = nil
            defaults.removeObject(forKey: Self.isoNameKey)
        }
    }

    // MARK: - The installer ISO

    /// Copies a picked ISO to `installer.iso`. The file work runs off the main
    /// thread; call this from a `Task` and watch `isBusy`.
    @discardableResult
    func importISO(from url: URL) async -> Bool {
        guard !isBusy else { return false }
        await MainActor.run {
            isBusy = true
            errorMessage = nil
        }
        let name = url.lastPathComponent
        let destination = isoURL
        let limit = Int64(DiscImportError.maximumBytes)
        let available = capacity(directory)
        do {
            _ = try await Task.detached(priority: .userInitiated) {
                try QEMUSpikeMedia.copyISO(
                    from: url,
                    to: destination,
                    maximumBytes: limit,
                    availableCapacity: available
                )
            }.value
            await MainActor.run {
                defaults.set(name, forKey: Self.isoNameKey)
                refresh()
                isBusy = false
            }
            return true
        } catch {
            await MainActor.run {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                isBusy = false
                refresh()
            }
            return false
        }
    }

    /// The file work behind `importISO`, with the limits passed in so tests
    /// can use small files.
    ///
    /// The picker hands over a copy in tmp, so a move costs one write instead
    /// of two. A source outside the container still has to be copied.
    static func copyISO(
        from url: URL,
        to destination: URL,
        maximumBytes: Int64,
        availableCapacity: Int64?
    ) throws -> Int64 {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        let size = Int64(values.fileSize ?? 0)
        guard size > 0 else { throw DiscImportError.empty }
        guard size <= maximumBytes else { throw DiscImportError.tooLarge }
        if let available = availableCapacity, available > 0, size > available {
            throw MediaError.noSpace(needed: size, available: available)
        }

        let manager = FileManager.default
        try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? manager.removeItem(at: destination)

        if DiscImport.isDisposableSource(url),
           (try? manager.moveItem(at: url, to: destination)) != nil {
            return size
        }
        do {
            try manager.copyItem(at: url, to: destination)
        } catch {
            try? manager.removeItem(at: destination)
            throw error
        }
        return size
    }

    func removeISO() {
        try? FileManager.default.removeItem(at: isoURL)
        defaults.removeObject(forKey: Self.isoNameKey)
        isoName = nil
        isoBytes = 0
        errorMessage = nil
    }

    // MARK: - The virtual disk

    /// Replaces `disk.img` with a fresh disk of `size`, writing nothing: the
    /// file is sparse, so it uses phone space only as the guest writes.
    @discardableResult
    func createDisk(size: DiskSize) -> Bool {
        createDisk(bytes: size.rawValue)
    }

    @discardableResult
    func createDisk(bytes: Int64) -> Bool {
        errorMessage = nil
        guard bytes > 0 else { return false }
        if let available = capacity(directory), available > 0, bytes > available {
            errorMessage = MediaError.noSpace(needed: bytes, available: available).errorDescription
            return false
        }
        do {
            try QEMUSpikeMedia.makeSparseDisk(at: diskURL, bytes: bytes)
            // A fresh disk has no installed system: boot entries for the old
            // one must not survive in efivars.fd.
            resetVarsStore()
            refresh()
            return true
        } catch {
            errorMessage = (error as? MediaError)?.errorDescription
                ?? MediaError.createFailed(error.localizedDescription).errorDescription
            refresh()
            return false
        }
    }

    /// Creates an empty file of `bytes` logical bytes without writing them.
    /// On APFS the space is allocated only when the guest writes a block.
    static func makeSparseDisk(at url: URL, bytes: Int64) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? manager.removeItem(at: url)
        guard manager.createFile(atPath: url.path, contents: nil) else {
            throw MediaError.createFailed("no file could be made at \(url.lastPathComponent)")
        }
        let handle = try FileHandle(forWritingTo: url)
        do {
            try handle.truncate(atOffset: UInt64(bytes))
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
    }

    func removeDisk() {
        try? FileManager.default.removeItem(at: diskURL)
        resetVarsStore()
        diskBytes = 0
        errorMessage = nil
    }

    // MARK: - The UEFI settings file

    /// True when the writable settings file QEMU's pflash unit 1 needs is on
    /// disk right now.
    var hasVarsStore: Bool { (Self.fileSize(at: varsURL) ?? 0) > 0 }

    /// Makes the writable UEFI settings file that pflash unit 1 needs. The
    /// bundled `edk2-i386-vars.fd` template is copied to `efivars.fd` on first
    /// use; later starts keep the file, so boot entries and settings survive
    /// between launches. Returns false and sets `errorMessage` when the
    /// template is not in this build or the copy fails.
    @discardableResult
    func prepareVarsStore() -> Bool {
        errorMessage = nil
        do {
            try QEMUSpikeMedia.makeVarsStore(at: varsURL, template: varsTemplate)
            return true
        } catch {
            errorMessage = (error as? MediaError)?.errorDescription
                ?? MediaError.firmwareStoreFailed(error.localizedDescription).errorDescription
            return false
        }
    }

    /// Copies the vars template when no settings file exists yet, or the
    /// existing one is empty. A missing or empty template is an error, so
    /// QEMU never starts UEFI without a writable settings file.
    static func makeVarsStore(at destination: URL, template: URL) throws {
        let manager = FileManager.default
        if let size = fileSize(at: destination), size > 0 { return }
        guard let templateSize = fileSize(at: template), templateSize > 0 else {
            throw MediaError.firmwareStoreFailed("\(template.lastPathComponent) is not in this build")
        }
        try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? manager.removeItem(at: destination)
        do {
            try manager.copyItem(at: template, to: destination)
        } catch {
            try? manager.removeItem(at: destination)
            throw MediaError.firmwareStoreFailed(error.localizedDescription)
        }
    }

    /// Removes the UEFI settings file; the next UEFI start copies the bundled
    /// template again. A removed or erased disk calls this, so boot entries
    /// cannot point at a disk that is gone.
    func resetVarsStore() {
        try? FileManager.default.removeItem(at: varsURL)
    }

    // MARK: - Helpers

    /// The file's logical size, read from the file system each time. URL
    /// resource values are cached on the URL, which kept a replaced disk's old
    /// size after it was made larger or smaller.
    static func fileSize(at url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber else { return nil }
        return size.int64Value
    }

    /// Free space iOS reports for the volume that holds the app's Documents
    /// folder, including space it can reclaim. A path that does not exist yet
    /// is walked up to its nearest existing folder, so the first visit can
    /// still show the number. Nil when the system cannot say.
    static func volumeCapacity(at url: URL) -> Int64? {
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path) {
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path { break }
            probe = parent
        }
        let values = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    static func byteText(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: bytes)
    }
}
