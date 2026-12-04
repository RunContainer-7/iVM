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

    private let spec: MachineSpec
    private let bootImage: () -> [UInt8]?
    private let instructionSlice = 60_000

    private var machine: RV32Machine?
    private var worker: Thread?
    private let lock = NSLock()
    private var stopRequested = false
    private var pauseRequested = false
    private var typed: [UInt8] = []

    init(spec: MachineSpec, bootImage: @escaping () -> [UInt8]?) {
        self.spec = spec
        self.bootImage = bootImage
    }

    deinit {
        lock.lock()
        stopRequested = true
        lock.unlock()
    }

    // MARK: - Control

    func start() {
        guard worker == nil else { return }

        guard spec.architecture.isBuiltIn else {
            state = .halted("\(spec.architecture.title) needs an external engine, which is not bundled yet.")
            return
        }
        guard let image = bootImage(), !image.isEmpty else {
            state = .halted("This machine has no boot image.")
            return
        }

        console.clear()
        let machine = RV32Machine(image: image, memoryBytes: spec.memoryBytes)
        self.machine = machine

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

    // MARK: - Worker

    private func run(_ machine: RV32Machine) {
        var reason: String?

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
            }

            let output = machine.takeOutput()
            if !output.isEmpty {
                console.append(output)
            }

            if let halt = halt {
                reason = halt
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
