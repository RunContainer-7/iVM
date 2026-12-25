import Foundation

/// The firmware the x86 engine boots on its q35 board: the staged edk2 UEFI
/// firmware through pflash, or SeaBIOS in the board's own flash. The choice
/// picks which files QEMU loads and whether a start needs a writable UEFI
/// settings file (`efivars.fd`).
enum QEMUFirmware: String, CaseIterable, Identifiable {
    case uefi
    case bios

    var id: String { rawValue }

    /// Name on the Boot media picker.
    var label: String {
        switch self {
        case .uefi: return "UEFI (EDK2)"
        case .bios: return "BIOS (SeaBIOS)"
        }
    }

    /// One line that helps pick the firmware for the attached ISO.
    var detail: String {
        switch self {
        case .uefi:
            return "For media that only boots under UEFI, such as Windows 10/11 and recent Linux ISOs. Edk2 runs from pflash; boot entries persist in efivars.fd."
        case .bios:
            return "For older media such as FreeDOS and Windows XP. SeaBIOS is enough for a BIOS-only installer."
        }
    }
}
