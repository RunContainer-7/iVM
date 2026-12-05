import Foundation

/// How a machine is meant to run. The picker is honest about which of these
/// the phone can actually do.
enum MachineMode: String, Codable, CaseIterable, Identifiable {
    case virtualise
    case emulate
    case simulate
    case teleoperate

    var id: String { rawValue }

    var title: String {
        switch self {
        case .virtualise: return "Virtualise"
        case .emulate: return "Emulate"
        case .simulate: return "Simulate"
        case .teleoperate: return "Teleoperate"
        }
    }

    var detail: String {
        switch self {
        case .virtualise: return "Run the guest on the real CPU, under a hypervisor"
        case .emulate: return "A CPU and devices modelled in software — the honest default"
        case .simulate: return "No machine at all: one program, syscalls handled by the app"
        case .teleoperate: return "Attach this console to a machine running somewhere else"
        }
    }

    var badge: String {
        switch self {
        case .virtualise: return "impossible on iOS"
        case .emulate: return "recommended"
        case .simulate: return "instant"
        case .teleoperate: return "planned"
        }
    }

    /// Only these two have an engine behind them today.
    var isSupported: Bool {
        self == .emulate || self == .simulate
    }

    var unavailableReason: String? {
        switch self {
        case .virtualise:
            return "iOS has no hypervisor API. Virtualization.framework is macOS-only, so this cannot work on an iPhone — not even with an entitlement. It stays in the list, disabled, so the reason is visible instead of missing."
        case .teleoperate:
            return "The remote transport is not built yet. Teleoperate needs an SSH or serial bridge feeding this console, and that arrives with a later release."
        default:
            return nil
        }
    }
}

/// What the machine powers on from. One value, deliberately: the create sheet,
/// the library card and the session all have to agree, and when they each kept
/// their own copy they disagreed.
///
/// - `demo` runs the bundled firmware.
/// - `image` runs the imported `boot.bin`.
/// - `disc` runs the attached disc's El Torito image, with no `.bin` at all.
///
/// A disc can be attached in any of these states — it is then a readable disc
/// the guest can open, not what boots.
enum BootSource: String, Codable, CaseIterable {
    case demo
    case image
    case disc
}

/// How hard the emulator is allowed to work. The slice is how many guest
/// instructions run before the console gets a turn; the sleep is what stops a
/// spin loop from heating the phone.
enum CPUSpeed: String, Codable, CaseIterable, Identifiable {
    case eco
    case balanced
    case fast

    var id: String { rawValue }

    var title: String {
        switch self {
        case .eco: return "Eco"
        case .balanced: return "Balanced"
        case .fast: return "Fast"
        }
    }

    var detail: String {
        switch self {
        case .eco: return "Smaller slices, more idle time — coolest"
        case .balanced: return "Responsive console without heating the phone"
        case .fast: return "Largest slices, no idle sleep — hottest"
        }
    }

    var instructionSlice: Int {
        switch self {
        case .eco: return 20_000
        case .balanced: return 60_000
        case .fast: return 240_000
        }
    }

    var idleSleep: TimeInterval {
        switch self {
        case .eco: return 0.010
        case .balanced: return 0.004
        case .fast: return 0
        }
    }
}

/// What a machine is made of. Deliberately small: the knobs the engine can
/// honour honestly are the ISA, the amount of RAM, the speed, the mode and the
/// boot media.
struct MachineSpec: Codable, Hashable {
    var architecture: Architecture = .riscv32
    var memoryMB: Int = 64
    var speed: CPUSpeed = .balanced
    /// Kept for readers older than `bootSource`: 0.2.x builds decide what to
    /// boot from this field alone. It is written, never read here — decisions
    /// go through `bootSource`.
    var usesDemoFirmware: Bool = true
    var mode: MachineMode = .emulate
    var bootSource: BootSource = .demo

    static let memoryRange = 32...512
    static let memoryStep = 32

    var memoryBytes: Int { memoryMB * 1024 * 1024 }

    private enum CodingKeys: String, CodingKey {
        case architecture
        case memoryMB
        case speed
        case usesDemoFirmware
        case mode
        case bootSource
    }

    init() {}

    // Machine records written by 0.1.0 have no `mode` key. Decoding them must
    // not fail: an older library opens as Emulate machines, which is what they
    // were.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        architecture = try container.decodeIfPresent(Architecture.self, forKey: .architecture) ?? .riscv32
        memoryMB = try container.decodeIfPresent(Int.self, forKey: .memoryMB) ?? 64
        speed = try container.decodeIfPresent(CPUSpeed.self, forKey: .speed) ?? .balanced
        usesDemoFirmware = try container.decodeIfPresent(Bool.self, forKey: .usesDemoFirmware) ?? true
        mode = try container.decodeIfPresent(MachineMode.self, forKey: .mode) ?? .emulate
        // 0.2.x records predate `bootSource`. Their two fields already said
        // what boots: the demo firmware or an imported image.
        bootSource = try container.decodeIfPresent(BootSource.self, forKey: .bootSource)
            ?? (usesDemoFirmware ? .demo : .image)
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
