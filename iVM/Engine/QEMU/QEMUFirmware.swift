import Foundation

/// The firmware the x86 engine boots on its q35 board: the staged edk2 UEFI
/// firmware through pflash, or SeaBIOS in the board's own flash. The Boot
/// media picker offers these cases; `QEMUEngine.Firmware` adds the settings
/// path a UEFI start needs.
enum QEMUFirmware: String, Codable, CaseIterable, Identifiable {
    case uefi
    case bios

    var id: String { rawValue }

    /// Short name for status lines.
    var name: String {
        switch self {
        case .uefi: return "UEFI"
        case .bios: return "BIOS"
        }
    }
}
