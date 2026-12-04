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

    /// Created on first use so the boot image can be read from disk lazily.
    lazy var session: MachineSession = {
        MachineSession(spec: spec, bootImage: { [weak self] in self?.loadBootImage() })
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

    var hasBootImage: Bool {
        FileManager.default.fileExists(atPath: bootImageURL.path)
    }

    func loadBootImage() -> [UInt8]? {
        if let data = try? Data(contentsOf: bootImageURL), !data.isEmpty {
            return [UInt8](data)
        }
        return spec.usesDemoFirmware ? FirmwareImage.program : nil
    }

    /// A short label for the card: what this thing actually boots.
    var provenance: String {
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
