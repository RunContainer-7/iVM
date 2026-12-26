import Combine
import Foundation

/// One machine in the library. A machine is a durable thing (id, name, spec,
/// folder on disk) wrapped around a runtime session that can be started and
/// stopped as often as you like.
final class VirtualMachine: ObservableObject, Identifiable {
    let id: UUID
    let createdAt: Date
    /// Editable from the settings sheet. RAM changes take effect on restart.
    @Published var spec: MachineSpec
    let folder: URL

    @Published var name: String

    /// Saved states shown by the overview. Empty until the folder is read.
    @Published private(set) var snapshots: [SnapshotSummary] = []

    /// Created on first use so the boot image and disc are read lazily.
    lazy var session: MachineSession = {
        MachineSession(
            specProvider: { [weak self] in self?.spec ?? MachineSpec() },
            bootImage: { [weak self] in self?.loadBootImage() },
            disc: { [weak self] in self?.loadDisc() },
            remoteProvider: { [weak self] in self?.remoteTarget() },
            stateDirectory: folder.appendingPathComponent("snapshots", isDirectory: true),
            bootImageProblem: { [weak self] in self?.bootImageProblem() ?? nil },
            qemuLaunch: { [weak self] in self?.makeQEMULaunch() }
        )
    }()

    init(id: UUID, name: String, createdAt: Date, spec: MachineSpec, folder: URL) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.spec = spec
        self.folder = folder
        self.snapshots = SnapshotStore.load(from: folder.appendingPathComponent("snapshots", isDirectory: true))
    }

    /// One folder per machine, one file per saved CPU state.
    var snapshotsFolder: URL {
        folder.appendingPathComponent("snapshots", isDirectory: true)
    }

    func reloadSnapshots() {
        snapshots = SnapshotStore.load(from: snapshotsFolder)
    }

    /// Asks the session to write the live CPU state. The session pauses the
    /// machine and finishes on its worker thread, so the published list is
    /// refreshed on the main queue afterwards.
    func saveState(named name: String) async throws -> SnapshotSummary {
        guard spec.architecture.supportsSnapshots else {
            throw SnapshotError.unsupported
        }
        let summary = try await session.saveState(named: name)
        await MainActor.run {
            self.reloadSnapshots()
        }
        return summary
    }

    func restoreSnapshot(_ snapshot: SnapshotSummary) {
        guard spec.architecture.supportsSnapshots else { return }
        session.restore(snapshot)
    }

    func deleteSnapshot(_ snapshot: SnapshotSummary) {
        SnapshotStore.remove(snapshot, from: snapshotsFolder)
        reloadSnapshots()
    }

    var bootImageURL: URL {
        folder.appendingPathComponent("boot.bin")
    }

    /// Read-only media for the RV32 disc device, and the installer ISO on an
    /// x86-64 machine (QEMU's read-only IDE CD).
    var discURL: URL {
        folder.appendingPathComponent("disc.img")
    }

    /// The writable raw hard disk an x86-64 machine installs onto. Sparse:
    /// phone space is used only as the guest writes.
    var diskURL: URL {
        folder.appendingPathComponent("disk.img")
    }

    /// The writable UEFI settings file (QEMU pflash unit 1).
    var varsURL: URL {
        folder.appendingPathComponent("efivars.fd")
    }

    var hasBootImage: Bool {
        // An empty file is not an image: the loader rejects it, so the card
        // must not claim one either.
        let values = try? bootImageURL.resourceValues(forKeys: [.fileSizeKey])
        return (values?.fileSize ?? 0) > 0
    }

    var hasDisc: Bool {
        FileManager.default.fileExists(atPath: discURL.path)
    }

    var hasDisk: Bool {
        (QEMUSpikeMedia.fileSize(at: diskURL) ?? 0) > 0
    }

    var diskBytes: Int64 {
        QEMUSpikeMedia.fileSize(at: diskURL) ?? 0
    }

    /// Why boot.bin cannot be loaded, when it exists but is larger than the
    /// engine will ever accept. Reading such a file into memory at Start is
    /// how a huge file dropped in through Files could close the app.
    func bootImageProblem() -> String? {
        guard spec.architecture == .riscv32 else { return nil }
        let usesBootFile = spec.mode == .simulate || (spec.mode == .emulate && spec.bootSource == .image)
        guard usesBootFile else { return nil }
        guard let values = try? bootImageURL.resourceValues(forKeys: [.fileSizeKey]),
              let size = values.fileSize, size > BootImage.maximumBytes else { return nil }
        let sizeMB = (size + 1024 * 1024 - 1) / (1024 * 1024)
        let limitMB = BootImage.maximumBytes / (1024 * 1024)
        return "boot.bin is \(sizeMB) MB. The largest boot image iVM loads is \(limitMB) MB. Import a smaller image, or replace boot.bin in Files."
    }

    /// Reads boot.bin only after its size is known to fit the engine limit.
    private func loadBootFile() -> [UInt8]? {
        if bootImageProblem() != nil { return nil }
        guard let data = try? Data(contentsOf: bootImageURL), !data.isEmpty else { return nil }
        return [UInt8](data)
    }

    func loadBootImage() -> [UInt8]? {
        // Teleoperate has no local medium at all: the other computer boots.
        if spec.mode == .teleoperate { return nil }
        // An x86-64 machine boots QEMU firmware from its ISO and disk; it has
        // no boot.bin.
        guard spec.architecture == .riscv32 else { return nil }
        // Simulate mode runs a program, never firmware: there is no machine to
        // boot. Whatever was imported is the program.
        if spec.mode == .simulate {
            return loadBootFile()
        }
        switch spec.bootSource {
        case .demo:
            return FirmwareImage.program
        case .image:
            return loadBootFile()
        case .disc:
            // No image on purpose: the session boots the disc's El Torito entry.
            return nil
        }
    }

    func loadDisc() -> DiscImage? {
        guard spec.architecture == .riscv32 else { return nil }
        guard hasDisc else { return nil }
        return try? DiscImage(url: discURL)
    }

    /// The launch request for QEMU: the installer ISO, the writable disk, the
    /// chosen firmware and RAM, and the machine's own folder for logs. The
    /// UEFI settings file is prepared by the engine just before it starts.
    func makeQEMULaunch() -> QEMUEngine.Launch? {
        guard spec.architecture == .x86_64, spec.mode == .emulate else { return nil }
        return QEMUEngine.Launch(
            name: "iVM: \(name)",
            memoryMB: spec.memoryMB,
            iso: hasDisc ? discURL : nil,
            disk: hasDisk ? diskURL : nil,
            firmware: spec.firmware,
            uefiVars: spec.firmware == .uefi ? varsURL : nil,
            logDirectory: folder
        )
    }

    /// Reads the disc's verdict off the main thread, for views that show it
    /// without blocking on a large mapped file.
    func readDiscInfo() async -> DiscInfo? {
        guard hasDisc else { return nil }
        let url = discURL
        return await Task.detached(priority: .userInitiated) {
            (try? DiscImage(url: url))?.info
        }.value
    }

    /// The address and password a Teleoperate session needs. The password is
    /// read from the Keychain here, never from the machine record.
    func remoteTarget() -> RemoteTarget? {
        guard let configuration = spec.remote else { return nil }
        return RemoteTarget(
            configuration: configuration,
            password: RemoteCredentialStore.password(for: id) ?? ""
        )
    }

    /// A short label for the card: what this thing actually boots.
    var provenance: String {
        if spec.mode == .teleoperate {
            return "remote desktop · \(spec.remote?.displayName ?? "no address")"
        }
        if spec.architecture == .x86_64 {
            guard hasDisc else { return "x86-64 · no installer ISO" }
            let disk = hasDisk ? QEMUSpikeMedia.byteText(diskBytes) : "no disk"
            return "ISO · disk \(disk) · \(spec.firmware.name)"
        }
        switch spec.bootSource {
        case .demo:
            return "demo firmware"
        case .image:
            return hasBootImage ? "custom image" : "no boot image"
        case .disc:
            return hasDisc ? "disc image" : "no boot image"
        }
    }

    var record: MachineRecord {
        MachineRecord(id: id, name: name, createdAt: createdAt, spec: spec)
    }
}

/// The persisted shape. Runtime state is never written to disk.
struct MachineRecord: Codable {
    var id: UUID
    var name: String
    var createdAt: Date
    var spec: MachineSpec
}
