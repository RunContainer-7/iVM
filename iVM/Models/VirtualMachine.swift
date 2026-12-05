import Combine
import Foundation

/// One machine in the library. A machine is a durable thing (id, name, spec,
/// folder on disk) wrapped around a runtime session that can be started and
/// stopped as often as you like.
final class VirtualMachine: ObservableObject, Identifiable {
    let id: UUID
    let createdAt: Date
    let spec: MachineSpec
    let folder: URL

    @Published var name: String

    /// Created on first use so the boot image and disc are read lazily.
    lazy var session: MachineSession = {
        MachineSession(
            spec: spec,
            bootImage: { [weak self] in self?.loadBootImage() },
            disc: { [weak self] in self?.loadDisc() }
        )
    }()

    init(id: UUID, name: String, createdAt: Date, spec: MachineSpec, folder: URL) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.spec = spec
        self.folder = folder
    }

    var bootImageURL: URL {
        folder.appendingPathComponent("boot.bin")
    }

    /// Read-only media, mounted by the guest through the disc device.
    var discURL: URL {
        folder.appendingPathComponent("disc.img")
    }

    var hasBootImage: Bool {
        FileManager.default.fileExists(atPath: bootImageURL.path)
    }

    var hasDisc: Bool {
        FileManager.default.fileExists(atPath: discURL.path)
    }

    func loadBootImage() -> [UInt8]? {
        if let data = try? Data(contentsOf: bootImageURL), !data.isEmpty {
            return [UInt8](data)
        }
        // Simulate mode runs a program, never firmware: there is no machine to
        // boot, so the demo image would be meaningless.
        guard spec.mode != .simulate else { return nil }
        return spec.usesDemoFirmware ? FirmwareImage.program : nil
    }

    func loadDisc() -> DiscImage? {
        guard hasDisc else { return nil }
        return try? DiscImage(url: discURL)
    }

    /// A short label for the card: what this thing actually boots.
    var provenance: String {
        if hasDisc { return "disc image" }
        if hasBootImage { return "custom image" }
        return spec.usesDemoFirmware ? "demo firmware" : "no boot image"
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
