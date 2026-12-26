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
        case .virtualise:
            return "Run the guest on the real CPU, under a hypervisor"
        case .emulate:
            return "A whole machine in software — CPU, RAM, UART, timer and a disc"
        case .simulate:
            return "No machine at all: one program, syscalls handled by the app"
        case .teleoperate:
            return "A remote desktop: this screen and keyboard drive another computer over VNC"
        }
    }

    var badge: String {
        switch self {
        case .virtualise: return "impossible on iOS"
        case .emulate: return "recommended"
        case .simulate: return "instant"
        case .teleoperate: return "remote"
        }
    }

    var symbol: String {
        switch self {
        case .virtualise: return "lock.shield"
        case .emulate: return "cpu"
        case .simulate: return "terminal"
        case .teleoperate: return "display"
        }
    }

    /// Virtualise is the only mode with no engine and no honest way to get one.
    var isSupported: Bool { self != .virtualise }

    /// Whether this mode runs code on the phone. Teleoperate does not: the
    /// other computer owns the CPU.
    var runsLocally: Bool { self == .emulate || self == .simulate }

    var unavailableReason: String? {
        guard self == .virtualise else { return nil }
        return "iOS has no hypervisor API. Virtualization.framework is macOS-only, so this cannot work on an iPhone — not even with an entitlement. It stays in the list, disabled, so the reason is visible instead of missing."
    }

    /// One sentence for the review page and the console.
    var promise: String {
        switch self {
        case .virtualise:
            return "Unavailable: iOS exposes no hypervisor."
        case .emulate:
            return "iVM owns the CPU: RV32IMA, modelled instruction by instruction."
        case .simulate:
            return "One program, no firmware, no boot — its ecalls become app calls."
        case .teleoperate:
            return "The other computer renders; iVM draws its screen and forwards input."
        }
    }
}

/// What the machine powers on from. One value, deliberately: the create flow,
/// the library card and the session all have to agree.
///
/// - `demo` runs the bundled firmware.
/// - `image` runs the imported `boot.bin`.
/// - `disc` runs the attached disc's El Torito image, with no `.bin` at all.
///
/// A disc can be attached in any of these states — when the source is not
/// `disc` it is a readable disc the guest can open, not what boots.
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

/// How the remote screen fills the phone. The server's own resolution is
/// always what is requested; this only decides how it is drawn.
enum RemoteScaling: String, Codable, CaseIterable, Identifiable {
    case fit
    case actual

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fit: return "Fit"
        case .actual: return "Actual size"
        }
    }

    var detail: String {
        switch self {
        case .fit: return "Scale the remote screen to fit the phone"
        case .actual: return "One remote pixel per point, panning where needed"
        }
    }
}

/// Where a Teleoperate machine points. The password is deliberately not here:
/// it lives in the Keychain, keyed by the machine's id, so the library file
/// never holds a secret.
struct RemoteConfiguration: Codable, Hashable {
    var host: String = ""
    var port: Int = 5900
    var viewOnly: Bool = false
    var scaling: RemoteScaling = .fit

    var displayName: String {
        host.isEmpty ? "no address" : "\(host):\(port)"
    }

    var isValid: Bool {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty
            && !trimmed.contains(" ")
            && trimmed.count <= 253
            && (1...65535).contains(port)
    }

    /// One line of validation, or nil when the address is usable.
    var validationMessage: String? {
        if host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Enter the host name or IP address of the computer."
        }
        if host.contains(" ") {
            return "A host name cannot contain spaces."
        }
        if host.trimmingCharacters(in: .whitespacesAndNewlines).count > 253 {
            return "The host name is longer than the 253 characters DNS allows."
        }
        if !(1...65535).contains(port) {
            return "The port must be between 1 and 65535. VNC uses 5900 by default."
        }
        return nil
    }

    /// Accepts what people actually paste: `mac.local`, `10.0.0.4`,
    /// `mac.local:5901`, `vnc://mac.local:5901/` and `[::1]:5900`.
    mutating func normalize() {
        let parsed = RemoteConfiguration.parse(host)
        host = parsed.host
        if let port = parsed.port {
            self.port = port
        }
        if !(1...65535).contains(port) {
            port = 5900
        }
    }

    static func parse(_ address: String) -> (host: String, port: Int?) {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["vnc://", "rfb://"] where text.lowercased().hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        while text.hasSuffix("/") {
            text.removeLast()
        }

        if text.hasPrefix("[") {
            if let close = text.firstIndex(of: "]") {
                let host = String(text[text.index(after: text.startIndex)..<close])
                let remainder = text[text.index(after: close)...]
                if remainder.hasPrefix(":"), let port = Int(remainder.dropFirst()) {
                    return (host, port)
                }
                return (host, nil)
            }
        }

        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 2, !parts[0].isEmpty, let port = Int(parts[1]) {
            return (String(parts[0]), port)
        }
        return (text, nil)
    }

    /// A trimmed copy with `host:port` split apart.
    var normalized: RemoteConfiguration {
        var copy = self
        copy.normalize()
        return copy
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
    /// Whether this machine may translate blocks when the kernel allows it.
    /// Off means the interpreter runs even on a host that grants executable
    /// pages — useful when a JIT bug is suspected, and honest either way.
    var wantsJIT: Bool = true
    /// Only set for Teleoperate machines.
    var remote: RemoteConfiguration? = nil
    /// Which firmware an x86-64 machine boots under. Ignored by RV32 machines.
    /// Existing records decode to UEFI.
    var firmware: QEMUFirmware = .uefi
    /// Whether the first-start controls page has been shown for this machine.
    /// Existing records decode to false, so they get the tour once.
    var hasSeenControlTips: Bool = false

    /// RV32 machine RAM: 32–512 MB in 32 MB steps.
    static let memoryRange = 32...512
    static let memoryStep = 32
    /// x86-64 machine RAM: 512 MB–4 GB in 512 MB steps. Windows and desktop
    /// Linux installers need far more than the RV32 engine's ceiling.
    static let x86MemoryRange = 512...4096
    static let x86MemoryStep = 512
    static let x86DefaultMemoryMB = 2048
    /// One owner for the RV32 allocation ceiling. The RV32 engine clamps to
    /// this even if a hand-edited library file asks for more. QEMU has its own
    /// `x86MemoryRange` and the same process memory check before it starts.
    static let maximumMemoryBytes = 512 * 1024 * 1024

    static func memoryRange(for architecture: Architecture) -> ClosedRange<Int> {
        architecture == .x86_64 ? x86MemoryRange : memoryRange
    }

    static func memoryStep(for architecture: Architecture) -> Int {
        architecture == .x86_64 ? x86MemoryStep : memoryStep
    }

    static func defaultMemoryMB(for architecture: Architecture) -> Int {
        architecture == .x86_64 ? x86DefaultMemoryMB : 64
    }

    var memoryBytes: Int { memoryMB * 1024 * 1024 }

    private enum CodingKeys: String, CodingKey {
        case architecture
        case memoryMB
        case speed
        case usesDemoFirmware
        case mode
        case bootSource
        case wantsJIT
        case remote
        case firmware
        case hasSeenControlTips
    }

    init() {}

    // Machine records written by 0.1.0 have no `mode` key. Decoding them must
    // not fail: an older library opens as Emulate machines, which is what they
    // were.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        architecture = try container.decodeIfPresent(Architecture.self, forKey: .architecture) ?? .riscv32
        // A library file can be edited in Files. Clamp its RAM to the range the
        // architecture actually allocates rather than trusting a number from disk.
        let range = MachineSpec.memoryRange(for: architecture)
        let storedMemory = try container.decodeIfPresent(Int.self, forKey: .memoryMB)
            ?? MachineSpec.defaultMemoryMB(for: architecture)
        memoryMB = min(max(storedMemory, range.lowerBound), range.upperBound)
        speed = try container.decodeIfPresent(CPUSpeed.self, forKey: .speed) ?? .balanced
        usesDemoFirmware = try container.decodeIfPresent(Bool.self, forKey: .usesDemoFirmware) ?? true
        mode = try container.decodeIfPresent(MachineMode.self, forKey: .mode) ?? .emulate
        // 0.2.x records predate `bootSource`. Their two fields already said
        // what boots: the demo firmware or an imported image.
        bootSource = try container.decodeIfPresent(BootSource.self, forKey: .bootSource)
            ?? (usesDemoFirmware ? .demo : .image)
        wantsJIT = try container.decodeIfPresent(Bool.self, forKey: .wantsJIT) ?? true
        remote = try container.decodeIfPresent(RemoteConfiguration.self, forKey: .remote)
        firmware = try container.decodeIfPresent(QEMUFirmware.self, forKey: .firmware) ?? .uefi
        hasSeenControlTips = try container.decodeIfPresent(Bool.self, forKey: .hasSeenControlTips) ?? false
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
        case .arm64: return "Requires an ARM64 engine"
        case .x86_64: return "QEMU x86-64 · TCI interpreter · 1 vCPU"
        }
    }

    var symbol: String {
        switch self {
        case .riscv32: return "cpu"
        case .arm64: return "applelogo"
        case .x86_64: return "pc"
        }
    }

    /// Only the bundled RV32I interpreter is built in. x86-64 runs through
    /// the in-process QEMU engine; ARM64 still has no engine.
    var isBuiltIn: Bool { self == .riscv32 }

    /// Whether the in-process QEMU engine can run this architecture.
    var runsOnQEMU: Bool { self == .x86_64 }

    /// Saved states are the RV32 engine's file format. QEMU owns its own CPU
    /// and RAM, so an x86-64 machine cannot be saved from the overview.
    var supportsSnapshots: Bool { self == .riscv32 }
}
