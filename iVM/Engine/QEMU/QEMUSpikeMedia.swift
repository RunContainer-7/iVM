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

        var errorDescription: String? {
            switch self {
            case .noSpace(let needed, let available):
                return "This needs \(QEMUSpikeMedia.byteText(needed)), but the phone has only \(QEMUSpikeMedia.byteText(available)) free."
            case .createFailed(let why):
                return "The disk could not be created: \(why)"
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

    let directory: URL
    let isoURL: URL
    let diskURL: URL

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
        availableCapacity: @escaping (URL) -> Int64? = QEMUSpikeMedia.volumeCapacity
    ) {
        self.directory = directory
        self.isoURL = directory.appendingPathComponent("installer.iso")
        self.diskURL = directory.appendingPathComponent("disk.img")
        self.defaults = defaults
        self.capacity = availableCapacity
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
        return parts.isEmpty ? "No media attached" : parts.joined(separator: " · ")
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
        diskBytes = 0
        errorMessage = nil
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
