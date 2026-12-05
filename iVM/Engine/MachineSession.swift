import Combine
import Foundation

/// Runs a machine on its own thread and owns everything the console needs.
///
/// The loop executes a slice of instructions, hands whatever the guest printed
/// to the console, then yields. Yielding matters: the demo firmware polls the
/// UART in a spin loop, so without it a stopped guest would burn a core.
final class MachineSession: ObservableObject {
    enum State: Equatable {
        case stopped
        case running
        case paused
        case halted(String)

        var isRunning: Bool {
            if case .running = self { return true }
            return false
        }

        var isPaused: Bool {
            if case .paused = self { return true }
            return false
        }

        var label: String {
            switch self {
            case .stopped: return "Stopped"
            case .running: return "Running"
            case .paused: return "Paused"
            case .halted: return "Halted"
            }
        }
    }

    @Published private(set) var state: State = .stopped
    let console = ConsoleBuffer()

    /// What is actually executing the guest. Deliberately not derived from
    /// capability: the probe can pass on a simulator while the interpreter is
    /// still the thing doing the work.
    enum EngineKind: Equatable {
        case interpreter(jitCapable: Bool)
        case simulate
        case unavailable

        var label: String {
            switch self {
            case .interpreter(let capable):
                return capable ? "Emulate · Interpreter · JIT capable" : "Emulate · Interpreter (no JIT)"
            case .simulate:
                return "Simulate · syscalls"
            case .unavailable:
                return "Unavailable"
            }
        }

        var symbol: String {
            switch self {
            case .simulate: return "arrow.triangle.2.circlepath"
            case .interpreter: return "cpu"
            case .unavailable: return "nosign"
            }
        }
    }

    let engineKind: EngineKind
    /// What is executing the guest, in the app's own words.
    var engineName: String { engineKind.label }
    /// The longer explanation, shown when the strip is tapped.
    let engineNote: String

    private let spec: MachineSpec
    private let bootImage: () -> [UInt8]?
    private let disc: () -> DiscImage?
    private let instructionSlice = 60_000

    private var machine: RV32Machine?
    private var worker: Thread?
    /// Set when the boot medium is a disc whose El Torito platform is not this
    /// CPU's. Foreign bytes can decode as legal RISC-V and run forever, so such
    /// a boot gets a budget instead of a guess.
    private var foreignBootPlatform: String?
    static let foreignBootBudget = 5_000_000
    private let lock = NSLock()
    private var stopRequested = false
    private var pauseRequested = false
    private var typed: [UInt8] = []

    init(spec: MachineSpec,
         bootImage: @escaping () -> [UInt8]?,
         disc: @escaping () -> DiscImage? = { nil }) {
        self.spec = spec
        self.bootImage = bootImage
        self.disc = disc

        switch spec.mode {
        case .simulate:
            engineKind = .simulate
            engineNote = "No machine is started. Your program runs directly and ecall is handled by the app: write (64) and exit (93). There is no firmware, no RAM image and no boot."
        case .emulate:
            engineKind = .interpreter(jitCapable: JITSupport.canCreateExecutableMemory)
            engineNote = JITSupport.engineDetail
        case .virtualise, .teleoperate:
            engineKind = .unavailable
            engineNote = spec.mode.unavailableReason ?? "This mode is not available."
        }
    }

    deinit {
        lock.lock()
        stopRequested = true
        lock.unlock()
    }

    var mode: MachineMode { spec.mode }

    // MARK: - Control

    func start() {
        guard worker == nil else { return }

        guard spec.mode.isSupported else {
            state = .halted(spec.mode.unavailableReason ?? "This mode is not available.")
            return
        }
        guard spec.architecture.isBuiltIn else {
            state = .halted("\(spec.architecture.title) needs an external engine, which is not bundled yet.")
            return
        }
        let discImage = disc()

        // A disc can be the boot medium: with no .bin, the El Torito image is
        // what the machine powers on from. This is how a disc built for
        // RV32IMA boots; a desktop ISO's x86 or UEFI image is loaded too, and
        // its bytes simply run as RISC-V.
        var image = bootImage() ?? []
        var discBoot: DiscBootEntry?
        // Only a machine that was told to boot its disc does so. Otherwise a
        // missing boot.bin would silently start the attached disc while the
        // library card still said "no boot image".
        if image.isEmpty, spec.mode == .emulate, spec.bootSource == .disc,
           let fromDisc = discImage?.bootImage() {
            image = fromDisc.bytes
            discBoot = fromDisc.entry
            foreignBootPlatform = fromDisc.entry.platform == "unknown" ? nil : fromDisc.entry.platform
        }

        guard !image.isEmpty else {
            state = .halted(missingBootReason(discImage))
            return
        }

        let machine = RV32Machine(image: image, memoryBytes: spec.memoryBytes, disc: discImage)
        machine.simulateSyscalls = spec.mode == .simulate
        self.machine = machine

        console.clear()
        if let banner = discBanner(discImage, booting: discBoot, imageBytes: image.count) {
            console.append(Array(banner.utf8))
        }

        lock.lock()
        stopRequested = false
        pauseRequested = false
        typed.removeAll()
        lock.unlock()

        state = .running

        let thread = Thread { [weak self] in
            self?.run(machine)
        }
        thread.name = "ivm.riscv"
        thread.qualityOfService = .userInteractive
        thread.stackSize = 512 * 1024
        worker = thread
        thread.start()
    }

    /// Why the machine could not power on, in the terms the create sheet used.
    private func missingBootReason(_ disc: DiscImage?) -> String {
        if spec.mode == .simulate {
            return "Simulate mode needs a RISC-V program. Import a .bin image."
        }
        guard spec.bootSource == .disc, let disc = disc else {
            return "This machine has no boot image."
        }
        guard disc.info.bootable else {
            return "This machine has no boot image and its disc has no boot catalog."
        }
        return "This machine has no boot image, and the disc's boot catalog points outside the image file."
    }

    func pause() {
        guard state.isRunning else { return }
        lock.lock()
        pauseRequested = true
        lock.unlock()
        state = .paused
    }

    func resume() {
        guard state.isPaused else { return }
        lock.lock()
        pauseRequested = false
        lock.unlock()
        state = .running
    }

    func stop() {
        lock.lock()
        stopRequested = true
        lock.unlock()
        if state.isPaused { state = .stopped }
    }

    func restart() {
        stop()
        // Give the worker a moment to notice the flag before starting again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.start()
        }
    }

    // MARK: - Input

    func send(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        lock.lock()
        typed.append(contentsOf: bytes)
        lock.unlock()
    }

    func send(_ text: String) {
        send(Array(text.utf8))
    }

    func sendKey(_ key: ConsoleKey) {
        send(key.bytes)
    }

    // MARK: - Disc banner

    /// What the guest cannot tell you about its own disc, printed before it
    /// boots: what the file is, and whether this engine can execute it.
    private func discBanner(_ disc: DiscImage?, booting: DiscBootEntry?, imageBytes: Int) -> String? {
        guard let disc = disc else { return nil }
        let fileCount = disc.info.files.count
        var lines = ["[disc] \(disc.info.summary)"]
        if fileCount > 0 {
            lines[0] += " · \(fileCount) file\(fileCount == 1 ? "" : "s")"
        }
        if let entry = booting {
            lines.append("[disc] booting the El Torito image: \(entry.platform), \(imageBytes) bytes, loaded at 0x8000_0000.")
            if entry.platform != "unknown" {
                lines.append("[disc] that image is \(entry.platform) code, and this engine is RV32IMA: it will run those bytes as RISC-V, which is not the program the disc meant to boot.")
            }
        } else if disc.info.bootable {
            let platforms = Set(disc.info.bootEntries.map { $0.platform })
            if platforms.contains("x86") || platforms.contains("UEFI") || platforms.contains("PowerPC") || platforms.contains("Mac") {
                lines.append("[disc] boot catalog is \(platforms.sorted().joined(separator: "/")): those bytes would run as RISC-V, not as the program on the disc. Sectors are readable at 0x1000_2000.")
            } else {
                lines.append("[disc] boot catalog found; sectors readable at 0x1000_2000, and the machine boots its .bin instead.")
            }
        } else {
            lines.append("[disc] no El Torito boot catalog — attached read-only for the guest to read.")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Worker

    private func run(_ machine: RV32Machine) {
        var reason: String?
        var executed = 0
        var printed = false
        let foreignPlatform = foreignBootPlatform

        while true {
            lock.lock()
            let shouldStop = stopRequested
            let shouldPause = pauseRequested
            let incoming = typed
            typed.removeAll(keepingCapacity: true)
            lock.unlock()

            if shouldStop {
                reason = nil
                break
            }
            if shouldPause {
                Thread.sleep(forTimeInterval: 0.02)
                continue
            }

            if !incoming.isEmpty {
                machine.receive(incoming)
            }

            var halt: String?
            for _ in 0..<instructionSlice {
                if let haltReason = machine.step() {
                    halt = haltReason
                    break
                }
                executed += 1
            }

            let output = machine.takeOutput()
            if !output.isEmpty {
                printed = true
                console.append(output)
            }

            if let halt = halt {
                reason = halt
                break
            }

            // A foreign boot image that has said nothing after five million
            // instructions is not booting, and no user can tell that from a
            // slow machine. Stop it and say why.
            if let foreignPlatform = foreignPlatform, !printed, executed >= Self.foreignBootBudget {
                reason = "This disc's \(foreignPlatform) boot image ran \(Self.foreignBootBudget) instructions without printing anything. The engine executes RISC-V, so that image is not booting."
                break
            }
            if incoming.isEmpty {
                Thread.sleep(forTimeInterval: 0.004)
            }
        }

        let tail = machine.takeOutput()
        if !tail.isEmpty {
            console.append(tail)
        }

        DispatchQueue.main.async {
            self.machine = nil
            self.worker = nil
            self.foreignBootPlatform = nil
            if let reason = reason {
                self.state = .halted(reason)
            } else {
                self.state = .stopped
            }
        }
    }
}

/// The keys a touch keyboard cannot send but a console needs.
enum ConsoleKey: String, CaseIterable, Identifiable {
    case escape
    case tab
    case returnKey
    case controlC
    case controlD
    case up
    case down
    case left
    case right

    var id: String { rawValue }

    var label: String {
        switch self {
        case .escape: return "esc"
        case .tab: return "tab"
        case .returnKey: return "return"
        case .controlC: return "⌃C"
        case .controlD: return "⌃D"
        case .up: return "↑"
        case .down: return "↓"
        case .left: return "←"
        case .right: return "→"
        }
    }

    var bytes: [UInt8] {
        switch self {
        case .escape: return [0x1B]
        case .tab: return [0x09]
        case .returnKey: return [0x0A]
        case .controlC: return [0x03]
        case .controlD: return [0x04]
        case .up: return [0x1B, 0x5B, 0x41]
        case .down: return [0x1B, 0x5B, 0x42]
        case .right: return [0x1B, 0x5B, 0x43]
        case .left: return [0x1B, 0x5B, 0x44]
        }
    }
}
