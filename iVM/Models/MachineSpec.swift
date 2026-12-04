import Foundation

/// What a machine is made of. Deliberately small: the only knobs the built-in
/// engine can honour honestly are the ISA and the amount of RAM.
struct MachineSpec: Codable, Hashable {
    var architecture: Architecture = .riscv32
    var memoryMB: Int = 64
    var usesDemoFirmware: Bool = true

    static let memoryRange = 32...512
    static let memoryStep = 32

    var memoryBytes: Int { memoryMB * 1024 * 1024 }

    var summary: String {
        "\(architecture.title) · \(memoryMB) MB"
    }
}

enum Architecture: String, Codable, CaseIterable, Identifiable {
    case riscv32
    case arm64
    case x86_64

    var id: String { rawValue }

    var title: String {
        switch self {
        case .riscv32: return "RISC-V 32"
        case .arm64: return "ARM64"
        case .x86_64: return "x86-64"
        }
    }

    var detail: String {
        switch self {
        case .riscv32: return "Built-in interpreter · 1 vCPU"
        case .arm64: return "Requires the QEMU engine"
        case .x86_64: return "Requires the QEMU engine"
        }
    }

    var symbol: String {
        switch self {
        case .riscv32: return "cpu"
        case .arm64: return "applelogo"
        case .x86_64: return "pc"
        }
    }

    /// Only the bundled RV32I interpreter ships today. External engines plug in
    /// behind `MachineSession` without any change to the library or the UI.
    var isBuiltIn: Bool { self == .riscv32 }
}
