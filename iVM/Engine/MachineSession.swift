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
        case jit
        case interpreter(jitCapable: Bool)
        case simulate
        case qemu
        case remote(String)
        case unavailable

        var label: String {
            switch self {
            case .jit:
                return "Emulate · JIT · ARM64 blocks"
            case .interpreter(let capable):
                return capable ? "Emulate · Interpreter · JIT available" : "Emulate · Interpreter (no JIT)"
            case .simulate:
                return "Simulate · syscalls"
            case .qemu:
                return "Emulate · QEMU x86-64 · TCI"
            case .remote(let name):
                return "Teleoperate · RFB · \(name)"
            case .unavailable:
                return "Unavailable"
            }
        }

        var symbol: String {
            switch self {
            case .simulate: return "arrow.triangle.2.circlepath"
            case .jit: return "bolt.fill"
            case .interpreter: return "cpu"
            case .qemu: return "pc"
            case .remote: return "display"
            case .unavailable: return "nosign"
            }
        }
    }

    @Published private(set) var engineKind: EngineKind = .unavailable
    /// What is executing the guest, in the app's own words.
    var engineName: String { engineKind.label }
    /// The longer explanation, shown when the strip is tapped.
    private(set) var engineNote: String = ""
    /// Slice size and idle sleep, adjustable while the machine runs.
    private var speedValue: CPUSpeed
    var speed: CPUSpeed {
        get {
            lock.lock()
            defer { lock.unlock() }
            return speedValue
        }
        set {
            lock.lock()
            speedValue = newValue
            lock.unlock()
        }
    }

    /// Read through a provider, not copied: the settings sheet edits the
    /// machine's spec, and a restart must see the RAM it chose.
    private let specProvider: () -> MachineSpec
    private var spec: MachineSpec { specProvider() }
    private let bootImage: () -> [UInt8]?
    private let disc: () -> DiscImage?
    private let remoteProvider: (() -> RemoteTarget?)?
    /// A reason boot.bin cannot be loaded (for example it is larger than the
    /// engine's 64 MB limit), checked before anything is read into memory.
    private let bootImageProblem: () -> String?
    /// Where saved states live. Nil only for a machine constructed without a
    /// folder (a test harness); a request without it refuses rather than
    /// writing somewhere odd.
    private let stateDirectory: URL?
    /// The remote desktop a Teleoperate machine runs. Always present so the UI
    /// has one stable object to observe; it only connects in that mode.
    let remote = RemoteSession()
    private var remoteCancellable: AnyCancellable?
    private var machine: RV32Machine?
    private var worker: Thread?
    /// Guards a save-state request racing the worker's exit. `worker` is nilled
    /// on the main queue, later than the thread's last instruction, so it is
    /// not enough to answer "is anybody there?"
    private var workerAlive = false
    /// How long a disc boot may stay silent before the session stops it. El
    /// Torito has no RISC-V platform id, so the catalog cannot tell us whether
    /// the image is code for this CPU; silence is the only honest signal.
    private let quietLimit: TimeInterval
    private let lock = NSLock()
    private var stopRequested = false
    private var pauseRequested = false
    private var typed: [UInt8] = []
    /// A state the next start should restore instead of booting a medium.
    private var pendingRestore: SnapshotSummary?
    /// A save-state request the worker services at an instruction boundary.
    private var captureRequest: CaptureRequest?
    /// Invalidates a pending restart when the user stops the machine.
    private var restartToken = 0
    /// Set when the user enables JIT while the machine is running. The worker
    /// installs the translator between slices; no restart is needed.
    private var jitRequested = false
    /// The x86-64 engine's launch request, built from the machine's live spec
    /// and files only when Start is pressed.
    private let qemuLaunch: () -> QEMUEngine.Launch?
    /// The in-process QEMU engine. Injected so a test can use its own engine
    /// instead of the shared one launch the app allows.
    private let qemu: QEMUEngine
    private var qemuCancellable: AnyCancellable?
    /// True while the user paused an x86-64 machine: QEMU's own state stays
    /// `.running` during a monitor pause, so this keeps the mirror honest.
    private var qemuPaused = false
    /// Invalidates an old VNC reconnect loop for the QEMU screen.
    private var qemuScreenAttempts = 0
    /// QEMU has no second launch in one process; this is the sentence the
    /// session shows when someone asks it to start again.
    static let qemuOnceReason = "QEMU can start only once per app launch. Close and reopen iVM to start the machine again."

    convenience init(spec: MachineSpec,
                     bootImage: @escaping () -> [UInt8]?,
                     disc: @escaping () -> DiscImage? = { nil },
                     stateDirectory: URL? = nil,
                     quietLimit: TimeInterval = 30,
                     bootImageProblem: @escaping () -> String? = { nil },
                     qemu: QEMUEngine = .shared,
                     qemuLaunch: @escaping () -> QEMUEngine.Launch? = { nil }) {
        self.init(
            specProvider: { spec },
            bootImage: bootImage,
            disc: disc,
            stateDirectory: stateDirectory,
            quietLimit: quietLimit,
            bootImageProblem: bootImageProblem,
            qemu: qemu,
            qemuLaunch: qemuLaunch
        )
    }

    init(specProvider: @escaping () -> MachineSpec,
         bootImage: @escaping () -> [UInt8]?,
         disc: @escaping () -> DiscImage? = { nil },
         remoteProvider: (() -> RemoteTarget?)? = nil,
         stateDirectory: URL? = nil,
         quietLimit: TimeInterval = 30,
         bootImageProblem: @escaping () -> String? = { nil },
         qemu: QEMUEngine = .shared,
         qemuLaunch: @escaping () -> QEMUEngine.Launch? = { nil }) {
        self.specProvider = specProvider
        self.bootImage = bootImage
        self.disc = disc
        self.remoteProvider = remoteProvider
        self.stateDirectory = stateDirectory
        self.quietLimit = quietLimit
        self.bootImageProblem = bootImageProblem
        self.qemu = qemu
        self.qemuLaunch = qemuLaunch
        let initial = specProvider()
        self.speedValue = initial.speed

        switch initial.mode {
        case .simulate:
            engineKind = .simulate
            engineNote = "No machine is started. Your program runs directly and ecall is handled by the app: write (64) and exit (93). There is no firmware, no RAM image and no boot."
        case .emulate:
            switch initial.architecture {
            case .riscv32:
                engineKind = .interpreter(jitCapable: JITSupport.canCreateExecutableMemory)
                engineNote = JITSupport.engineDetail
            case .x86_64:
                engineKind = .qemu
                engineNote = "UTM SE's QEMU x86-64 engine runs this machine in-process with its TCI interpreter (no JIT). The screen is QEMU's VGA output, drawn through iVM's RFB client; the guest has no network adapter."
            case .arm64:
                engineKind = .unavailable
                engineNote = "ARM64 needs an engine that is not bundled yet. iVM runs RV32IMA and x86-64 (QEMU) machines today."
            }
        case .teleoperate:
            engineKind = .remote(initial.remote?.displayName ?? "no address")
            engineNote = "iVM is an RFB (VNC) client. The other computer renders its own screen and sends it here; pointer, scroll and keyboard are forwarded. No code is emulated on this phone."
        case .virtualise:
            engineKind = .unavailable
            engineNote = initial.mode.unavailableReason ?? "This mode is not available."
        }

        // The console and the library card read `state`, whichever engine is
        // behind it: mirror the remote session's state into the same place.
        remoteCancellable = remote.$state
            .receive(on: RunLoop.main)
            .sink { [weak self] state in
                self?.mirrorRemote(state)
            }
        // QEMU publishes on its own thread; the session's state is read by
        // SwiftUI, so mirror it on the main queue. The first value is only
        // the engine's current state (possibly from an earlier machine), not
        // a transition for this session, so it is dropped.
        qemuCancellable = qemu.$state
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] state in
                self?.mirrorQEMU(state)
            }
    }

    /// Re-asks the kernel after the user enables JIT in StikDebug.
    ///
    /// If the answer changed while a machine is running, the worker installs
    /// the translator between slices — the whole point of enabling JIT is not
    /// having to throw away the running guest to use it.
    func recheckJIT() {
        JITSupport.refresh()
        guard spec.mode.runsLocally, spec.architecture == .riscv32 else { return }
        if machine?.jitActive == true, machine?.jitHasRun == true {
            engineKind = .jit
        } else {
            engineKind = .interpreter(jitCapable: JITSupport.canCreateExecutableMemory)
        }

        if JITSupport.canCreateExecutableMemory, worker != nil, spec.wantsJIT, machine?.jitActive != true {
            lock.lock()
            jitRequested = true
            lock.unlock()
            engineNote = "Executable pages are available. This machine switches to the ARM64 translator on its next slice."
        } else {
            engineNote = JITSupport.engineDetail
        }
    }

    /// Keeps one `state` for two very different engines.
    private func mirrorRemote(_ state: RemoteSession.State) {
        guard spec.mode == .teleoperate else { return }
        switch state {
        case .idle:
            // Also covers leaving a failed connection: the next visit must be
            // able to start again, not inherit a halt from the last attempt.
            if self.state != .stopped {
                self.state = .stopped
            }
        case .connecting, .authenticating, .connected:
            self.state = .running
        case .failed(let message):
            halt(message)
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
        restartToken += 1

        if spec.mode == .teleoperate {
            startRemote()
            return
        }
        if spec.architecture == .x86_64 {
            startQEMU()
            return
        }
        guard worker == nil else { return }

        EngineLog.write("start: mode=\(spec.mode.rawValue) arch=\(spec.architecture.rawValue) ram=\(spec.memoryMB)MB speed=\(spec.speed.rawValue) jitWanted=\(spec.wantsJIT) jitAllowed=\(JITSupport.canCreateExecutableMemory)")

        guard spec.mode.isSupported else {
            halt(spec.mode.unavailableReason ?? "This mode is not available.")
            return
        }
        guard spec.architecture.isBuiltIn else {
            halt("\(spec.architecture.title) needs an external engine, which is not bundled yet.")
            return
        }
        let discImage = disc()

        // A restore is a start with an existing CPU state instead of a medium.
        // It is consumed once, so a later Start after Stop boots normally.
        if let snapshot = pendingRestore {
            pendingRestore = nil
            startRestored(snapshot, disc: discImage)
            return
        }

        // A disc can be the boot medium: with no .bin, the El Torito image is
        // what the machine powers on from. This is how a disc built for
        // RV32IMA boots. A PC installer's image is loaded into RAM too — but
        // its header says it is x86 or UEFI code, and executing that as RISC-V
        // is how a machine used to crash. `refusesToBoot` stops it here, with
        // the reason printed, before any RAM is allocated.
        if let problem = bootImageProblem() {
            halt(problem)
            return
        }
        var image = bootImage() ?? []
        var sourceBytes = image.count
        var discBoot: DiscBootEntry?

        // Refuse a foreign boot image before reading its bytes into memory or
        // allocating RAM. This is the difference between a message and a
        // machine that executes an installer's x86 code as RISC-V.
        if image.isEmpty, spec.mode == .emulate, spec.bootSource == .disc,
           let disc = discImage, let entry = disc.info.preferredBootEntry,
           disc.info.canBootEngine, !disc.info.bootsOnThisEngine {
            _ = refusesToBoot(disc, entry: entry)
            return
        }

        // Only a machine that was told to boot its disc does so. Otherwise a
        // missing boot.bin would silently start the attached disc while the
        // library card still said "no boot image".
        if image.isEmpty, spec.mode == .emulate, spec.bootSource == .disc,
           let fromDisc = discImage?.bootImage() {
            image = fromDisc.bytes
            sourceBytes = image.count
            discBoot = fromDisc.entry
        }

        guard !image.isEmpty else {
            halt(missingBootReason(discImage))
            return
        }

        // Every medium goes through the same importer. An ELF becomes the flat
        // image the CPU starts on — including a disc's El Torito image, which
        // is often the kernel ELF itself — and a flat image passes through.
        // A boot.bin can also be replaced outside the create flow (the folder
        // is in Files), and RAM can be lowered after import, so validate here
        // too and never run a truncated kernel as if it were complete.
        do {
            image = try BootImage.flatImage(from: image)
        } catch {
            halt(error.localizedDescription)
            return
        }
        do {
            try BootImage.validateFit(imageBytes: image.count, ramBytes: spec.memoryBytes)
        } catch {
            halt(error.localizedDescription)
            return
        }

        // iOS does not throw when an allocation passes the app's memory limit;
        // it terminates the app. Ask first and say which setting to lower.
        if let refusal = MemoryBudget.refusalMessage(
            requestedBytes: spec.memoryBytes,
            availableBytes: MemoryBudget.availableBytes
        ) {
            console.clear()
            console.append(Array("[memory] \(refusal)\n".utf8))
            halt(refusal)
            return
        }

        // A disc image with no recognizable header is attempted, but never
        // translated: arbitrary 32-bit words can look like legal RISC-V, and a
        // translated block executes them as real ARM64. The interpreter stops
        // on the first word the ISA does not have, which is how a foreign
        // boot sector stays a halt instead of a crash.
        let unverifiedDisc = discBoot != nil && discImage?.info.bootArchitecture == .flat
        let machine = RV32Machine(
            image: image,
            memoryBytes: spec.memoryBytes,
            disc: discImage,
            enableJIT: spec.wantsJIT && !unverifiedDisc
        )
        machine.simulateSyscalls = spec.mode == .simulate
        self.machine = machine
        EngineLog.write("machine ready: ram=\(machine.memoryBytes / (1024 * 1024))MB jitActive=\(machine.jitActive) image=\(image.count) bytes")
        if spec.mode == .simulate {
            engineKind = .simulate
        } else if machine.jitActive {
            // Do not claim JIT until a translated block has actually run. The
            // strip flips in the worker below on the first block.
            engineKind = .interpreter(jitCapable: true)
            engineNote = "Executable pages are available. The first translated block switches this machine to the ARM64 translator; until then the interpreter runs."
        } else {
            engineKind = .interpreter(jitCapable: JITSupport.canCreateExecutableMemory)
            engineNote = JITSupport.engineDetail
        }

        console.clear()
        if let banner = discBanner(discImage, booting: discBoot, imageBytes: image.count, sourceBytes: sourceBytes) {
            console.append(Array(banner.utf8))
        }
        if unverifiedDisc, spec.wantsJIT {
            console.append(Array("[disc] this image has no header to prove its CPU, so the ARM64 translator is off for this boot.\n".utf8))
        }

        lock.lock()
        stopRequested = false
        pauseRequested = false
        typed.removeAll()
        lock.unlock()

        state = .running
        launchWorker(machine, discBoot: discBoot != nil)
    }

    /// Starts an x86-64 machine on the in-process QEMU engine. QEMU owns its
    /// own thread and main loop, so it replaces the RV32 worker: its state is
    /// mirrored into this session, and its loopback VNC server is connected to
    /// the session's `remote` for the console screen.
    private func startQEMU() {
        guard spec.mode == .emulate else {
            halt("x86-64 machines run in Emulate mode only.")
            return
        }
        guard !state.isRunning, !state.isPaused else { return }
        EngineLog.write("start: mode=emulate arch=x86_64 ram=\(spec.memoryMB)MB firmware=\(spec.firmware.rawValue) engine=qemu")
        guard !qemu.hasStarted else {
            halt(MachineSession.qemuOnceReason)
            return
        }
        guard let launch = qemuLaunch() else {
            halt("This x86-64 machine has no media attached. Create it again with an installer ISO and a disk.")
            return
        }
        let range = MachineSpec.memoryRange(for: .x86_64)
        if let refusal = MemoryBudget.refusalMessage(
            requestedBytes: spec.memoryBytes,
            availableBytes: MemoryBudget.availableBytes,
            range: range,
            step: MachineSpec.memoryStep(for: .x86_64)
        ) {
            halt(refusal)
            return
        }
        lock.lock()
        stopRequested = false
        pauseRequested = false
        typed.removeAll()
        lock.unlock()
        qemuPaused = false
        qemuScreenAttempts += 1
        state = .running
        qemu.start(launch)
    }

    /// Mirrors QEMU's state into the one state label every view reads.
    private func mirrorQEMU(_ engineState: QEMUEngine.State) {
        guard spec.architecture == .x86_64, spec.mode == .emulate else { return }
        switch engineState {
        case .idle:
            break
        case .starting:
            if !state.isRunning, !state.isPaused {
                state = .running
            }
        case .running:
            if !qemuPaused {
                state = .running
            }
            connectScreen()
        case .failed(let why):
            qemuPaused = false
            qemuScreenAttempts += 1
            remote.disconnect()
            halt("QEMU: \(why)")
        case .exited:
            qemuPaused = false
            qemuScreenAttempts += 1
            remote.disconnect()
            state = .stopped
        }
    }

    /// The last lines of this machine's QEMU log, for the QEMU console's log
    /// sheet. Empty before QEMU has started or for a non-QEMU machine.
    func qemuLogTail() -> String {
        guard spec.architecture == .x86_64 else { return "" }
        return qemu.logTail()
    }

    /// Reconnects the console's VNC view to QEMU's loopback server. Called
    /// when QEMU reports it is running and by the screen's reconnect button.
    func connectScreen() {
        guard spec.architecture == .x86_64, spec.mode == .emulate else { return }
        qemuScreenAttempts += 1
        connectQEMUScreen(attempt: 0, token: qemuScreenAttempts)
    }

    /// QEMU's VNC server starts with its main loop, so the first connection
    /// can be refused. Retry on the main queue for up to 30 seconds instead
    /// of showing one connection error.
    private func connectQEMUScreen(attempt: Int, token: Int) {
        guard spec.architecture == .x86_64, spec.mode == .emulate else { return }
        guard qemu.state == .running, token == qemuScreenAttempts else { return }
        guard attempt < 60, !remote.state.isConnected else { return }
        if !remote.state.isBusy {
            remote.connect(qemu.target)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self = self, self.qemu.state == .running, token == self.qemuScreenAttempts else { return }
            if self.remote.state.isConnected { return }
            self.connectQEMUScreen(attempt: attempt + 1, token: token)
        }
    }

    /// Drops the current VNC link and connects again; the screen's retry.
    func reconnectScreen() {
        remote.disconnect()
        connectScreen()
    }

    /// Stops drawing QEMU's screen (when the console closes). The machine keeps
    /// running; `connectScreen()` reconnects when the console opens again.
    func disconnectScreen() {
        qemuScreenAttempts += 1
        remote.disconnect()
    }

    /// Puts a saved CPU back on its worker thread, paused so the user can look
    /// at the overview and press Start. Nothing boots: RAM and PC come from
    /// the file, and the disc is re-opened read-only so its sectors still work.
    private func startRestored(_ snapshot: SnapshotSummary, disc: DiscImage?) {
        guard let directory = stateDirectory else {
            halt(SnapshotError.noStorage.localizedDescription)
            return
        }
        let url = SnapshotStore.url(for: snapshot, in: directory)

        // Read only the header first: a large saved state must be checked
        // against the process budget before its RAM is pulled into memory.
        let header: Data
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var collected = Data()
            while collected.count < MachineSnapshot.headerBytes {
                let want = MachineSnapshot.headerBytes - collected.count
                guard let part = try handle.read(upToCount: want), !part.isEmpty else { break }
                collected.append(part)
            }
            guard collected.count == MachineSnapshot.headerBytes else {
                throw SnapshotError.corrupt("the saved state is truncated")
            }
            header = collected
        } catch let error as SnapshotError {
            halt(error.localizedDescription)
            return
        } catch {
            halt("The saved state could not be read: \(error.localizedDescription)")
            return
        }

        let expectedBytes: Int
        do {
            expectedBytes = try MachineSnapshot.headerRAMBytes(header)
            guard expectedBytes == spec.memoryBytes else {
                throw SnapshotError.memoryChanged(
                    haveMB: spec.memoryMB,
                    needMB: expectedBytes / (1024 * 1024)
                )
            }
        } catch {
            halt(error.localizedDescription)
            return
        }

        if let refusal = MemoryBudget.restoreRefusalMessage(
            requestedBytes: expectedBytes,
            availableBytes: MemoryBudget.availableBytes
        ) {
            console.clear()
            console.append(Array("[memory] \(refusal)\n".utf8))
            halt(refusal)
            return
        }

        let machine: RV32Machine
        do {
            machine = try RV32Machine.machine(restoringFrom: url, disc: disc, enableJIT: spec.wantsJIT)
        } catch {
            halt(error.localizedDescription)
            return
        }

        machine.simulateSyscalls = spec.mode == .simulate
        self.machine = machine
        EngineLog.write("restore ready: ram=\(machine.memoryBytes / (1024 * 1024))MB jitActive=\(machine.jitActive)")
        if spec.mode == .simulate {
            engineKind = .simulate
            engineNote = "Restored state runs in Simulate mode: ecall is handled by the app, as before."
        } else if machine.jitActive {
            engineKind = .interpreter(jitCapable: true)
            engineNote = "Executable pages are available. The first translated block after Start switches this machine to the ARM64 translator."
        } else {
            engineKind = .interpreter(jitCapable: JITSupport.canCreateExecutableMemory)
            engineNote = JITSupport.engineDetail
        }

        console.clear()
        let stamp = snapshot.createdAt.formatted(date: .abbreviated, time: .shortened)
        let banner = "[state] restored \"\(snapshot.name)\" · saved \(stamp) · \(snapshot.memoryMB) MB\n"
            + "[state] the CPU is paused at 0x\(String(format: "%08X", machine.programCounter)) with \(machine.memoryBytes / (1024 * 1024)) MB of RAM.\n"
        console.append(Array(banner.utf8))

        lock.lock()
        stopRequested = false
        pauseRequested = true
        typed.removeAll()
        jitRequested = false
        lock.unlock()

        state = .paused
        launchWorker(machine, discBoot: false)
    }

    private func launchWorker(_ machine: RV32Machine, discBoot: Bool) {
        let startedWithJIT = machine.jitActive
        let thread = Thread { [weak self] in
            self?.run(machine, discBoot: discBoot, startedWithJIT: startedWithJIT)
        }
        thread.name = "ivm.riscv"
        thread.qualityOfService = .userInteractive
        thread.stackSize = 512 * 1024
        worker = thread
        lock.lock()
        workerAlive = true
        lock.unlock()
        EngineLog.write("worker launching: discBoot=\(discBoot) jit=\(startedWithJIT)")
        thread.start()
    }

    /// One place where a refusal reaches the state label and the engine log.
    private func halt(_ reason: String) {
        EngineLog.write("halt: \(reason)")
        state = .halted(reason)
    }

    /// A boot image for a different CPU is not something this engine can run,
    /// and pretending otherwise used to execute x86 bytes as RISC-V. The
    /// header is enough to know before one instruction runs.
    private func refusesToBoot(_ disc: DiscImage, entry: DiscBootEntry) -> Bool {
        guard disc.info.canBootEngine, !disc.info.bootsOnThisEngine else {
            return false
        }
        let architecture = disc.info.bootArchitecture
        let what: String
        if let architecture = architecture, architecture != .flat {
            what = architecture.title
        } else {
            what = disc.info.guestMedia.title
        }
        let reason = "The disc's boot image is \(what) code. This engine executes RV32IMA only, so it was not started."
        console.clear()
        var text = "[disc] \(disc.info.summary)\n"
        text += "[disc] boot image: \(entry.platform) El Torito · \(entry.mediaName)"
        if let architecture = architecture {
            text += " · \(architecture.title)"
        }
        text += "\n[disc] \(disc.info.compatibilityNote)\n"
        text += "[disc] \(reason)\n"
        console.append(Array(text.utf8))
        halt(reason)
        return true
    }

    private func startRemote() {
        guard let target = remoteProvider?() else {
            halt("This remote desktop has no address. Add one in Settings.")
            return
        }
        let configuration = target.configuration.normalized
        guard configuration.isValid else {
            halt(configuration.validationMessage ?? "The remote address is not valid.")
            return
        }
        engineKind = .remote(configuration.displayName)
        engineNote = "iVM is an RFB (VNC) client. The other computer renders its own screen and sends it here; pointer, scroll and keyboard are forwarded. No code is emulated on this phone."
        state = .running
        remote.connect(RemoteTarget(configuration: configuration, password: target.password))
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
        return "This machine has no boot image, and the disc's boot entry points outside the image file, or its ELF is truncated."
    }

    func pause() {
        // A remote desktop belongs to the other computer: pausing the phone
        // would only stop the picture, not the machine. Say so by refusing.
        guard spec.mode.runsLocally, state.isRunning else { return }
        if spec.architecture == .x86_64 {
            qemuPaused = true
            state = .paused
            qemu.pause { [weak self] ok in
                // The monitor socket did not answer: do not keep showing a
                // pause that QEMU never received.
                guard let self = self, !ok, self.qemuPaused, self.state.isPaused else { return }
                self.qemuPaused = false
                self.state = .running
            }
            return
        }
        lock.lock()
        pauseRequested = true
        lock.unlock()
        state = .paused
    }

    func resume() {
        guard spec.mode.runsLocally, state.isPaused else { return }
        if spec.architecture == .x86_64 {
            qemuPaused = false
            state = .running
            qemu.resume { [weak self] ok in
                guard let self = self, !ok, self.state.isRunning else { return }
                self.qemuPaused = true
                self.state = .paused
            }
            return
        }
        lock.lock()
        pauseRequested = false
        lock.unlock()
        state = .running
    }

    func stop() {
        // A Stop is also a veto on any restart that is waiting for the worker,
        // including a snapshot restore: Start after Stop must boot the medium,
        // not silently bring back the state the user stopped.
        pendingRestore = nil
        restartToken += 1
        if spec.mode == .teleoperate {
            remote.disconnect()
            state = .stopped
            return
        }
        if spec.architecture == .x86_64 {
            qemuScreenAttempts += 1
            remote.disconnect()
            qemuPaused = false
            if state.isRunning || state.isPaused {
                qemu.stop()
                state = .stopped
            }
            return
        }
        lock.lock()
        stopRequested = true
        lock.unlock()
        if state.isPaused { state = .stopped }
    }

    func restart() {
        if spec.architecture == .x86_64 {
            stop()
            if qemu.hasStarted {
                halt(MachineSession.qemuOnceReason)
            } else {
                start()
            }
            return
        }
        stop()
        let token = restartToken
        startWhenWorkerExits(attempts: 0, token: token)
    }

    /// Writes the live machine to a saved state and leaves it paused. The
    /// worker owns the registers, so the file is written by that thread at an
    /// instruction boundary; the caller just waits for the result.
    func saveState(named name: String) async throws -> SnapshotSummary {
        guard spec.architecture.supportsSnapshots else {
            throw SnapshotError.unsupported
        }
        guard spec.mode.runsLocally, machine != nil else {
            throw SnapshotError.notRunning
        }
        guard let directory = stateDirectory else {
            throw SnapshotError.noStorage
        }

        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<SnapshotSummary, Error>) in
            lock.lock()
            // Checked under the same lock the worker uses to publish its exit,
            // so a request cannot be queued after the thread has finished.
            guard workerAlive, captureRequest == nil else {
                let error: SnapshotError = workerAlive ? .busy : .notRunning
                lock.unlock()
                continuation.resume(throwing: error)
                return
            }
            captureRequest = CaptureRequest(name: name, directory: directory) { result in
                continuation.resume(with: result)
            }
            pauseRequested = true
            lock.unlock()

            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if self.state.isRunning {
                    self.state = .paused
                }
                self.engineNote = "The machine paused at an instruction boundary to write its state to disk."
            }
        }
    }

    /// Replaces the machine with a saved state and starts it paused. The file
    /// is opened on the next start, so a missing or corrupt snapshot is a halt
    /// with a reason instead of a crash here.
    func restore(_ snapshot: SnapshotSummary) {
        guard spec.mode.runsLocally, spec.architecture.supportsSnapshots else { return }
        stop()
        // Set after Stop: Stop clears a pending restore on purpose.
        pendingRestore = snapshot
        let token = restartToken
        startWhenWorkerExits(attempts: 0, token: token)
    }

    /// `start()` refuses while the old worker is still alive. A slow slice can
    /// outlive one fixed delay, so poll until it is really gone instead of
    /// silently leaving the machine stopped.
    private func startWhenWorkerExits(attempts: Int, token: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self = self, token == self.restartToken else { return }
            if self.worker == nil {
                self.start()
            } else if attempts < 30 {
                self.startWhenWorkerExits(attempts: attempts + 1, token: token)
            }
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
    private func discBanner(_ disc: DiscImage?, booting: DiscBootEntry?, imageBytes: Int, sourceBytes: Int) -> String? {
        guard let disc = disc else { return nil }
        let fileCount = disc.info.files.count
        var lines = ["[disc] \(disc.info.summary)"]
        if fileCount > 0 {
            lines[0] += " · \(fileCount) file\(fileCount == 1 ? "" : "s")"
        }
        if let entry = booting {
            if imageBytes != sourceBytes {
                lines.append("[disc] booting the El Torito image: \(sourceBytes) bytes on disc, flattened to \(imageBytes) bytes at 0x8000_0000 (\(entry.mediaName)).")
            } else {
                lines.append("[disc] booting the El Torito image: \(imageBytes) bytes, loaded at 0x8000_0000 (\(entry.mediaName)).")
            }
            lines.append("[disc] the catalog cannot say which architecture this image is for, so it runs as RISC-V; if nothing appears within \(Int(quietLimit)) seconds the session stops it.")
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

    private func run(_ machine: RV32Machine, discBoot: Bool, startedWithJIT jitAtStart: Bool) {
        var startedWithJIT = jitAtStart
        var reason: String?
        var printed = false
        var lastOutput = Date()
        var reportedJITFailure = false
        var reportedJITStart = false
        var loggedFirstSlice = false

        while true {
            lock.lock()
            let shouldStop = stopRequested
            let shouldPause = pauseRequested
            let enableJIT = jitRequested
            jitRequested = false
            let incoming = typed
            let capture = captureRequest
            captureRequest = nil
            typed.removeAll(keepingCapacity: true)
            lock.unlock()

            if shouldStop {
                capture?.finish(.failure(SnapshotError.notRunning))
                reason = nil
                break
            }

            // Saving state happens here, between slices, while the registers
            // and RAM are not being read by the CPU loop. The machine stays
            // paused afterwards, so the file is one consistent moment.
            if let capture = capture {
                do {
                    let data = machine.savedState()
                    let summary = try SnapshotStore.write(data, named: capture.name, to: capture.directory)
                    capture.finish(.success(summary))
                } catch {
                    capture.finish(.failure(error))
                }
                lastOutput = Date()
                continue
            }

            // Enabling JIT while the machine runs installs the translator
            // here, between slices, where the registers and RAM are idle.
            if enableJIT, spec.wantsJIT, !machine.jitActive {
                machine.installJIT()
                if machine.jitActive {
                    startedWithJIT = true
                    reportedJITFailure = false
                }
            }
            if shouldPause {
                // Paused time is not silence: the guest is not running.
                lastOutput = Date()
                Thread.sleep(forTimeInterval: 0.02)
                continue
            }

            if !incoming.isEmpty {
                machine.receive(incoming)
            }

            if !loggedFirstSlice {
                loggedFirstSlice = true
                let pcText = String(format: "0x%08X", machine.programCounter)
                EngineLog.write("first slice: pc=\(pcText) engine=\(machine.jitActive ? "JIT" : "interpreter")")
            }

            let halt = machine.runSlice(speed.instructionSlice)

            if startedWithJIT, !reportedJITStart, machine.jitHasRun {
                reportedJITStart = true
                EngineLog.write("first translated block ran")
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.state.isRunning else { return }
                    self.engineKind = .jit
                    self.engineNote = "RISC-V blocks are translated to ARM64 in executable memory and run directly; CSRs, syscalls and non-RAM accesses hand back to the interpreter."
                }
            }

            // The probe can pass and a later page mapping or execution still
            // fail (memory pressure, a hardened system). Stop claiming JIT
            // the moment the interpreter is the engine that is really running.
            if startedWithJIT, !reportedJITFailure, !machine.jitActive {
                reportedJITFailure = true
                EngineLog.write("translator stopped; interpreter continues")
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.state.isRunning else { return }
                    self.engineKind = .interpreter(jitCapable: JITSupport.canCreateExecutableMemory)
                    self.engineNote = "The translator stopped, so the interpreter took over. Restart to try the translator again."
                }
            }

            let output = machine.takeOutput()
            if !output.isEmpty {
                printed = true
                lastOutput = Date()
                console.append(output)
            }

            if let halt = halt {
                reason = halt
                break
            }

            // A disc image that has said nothing for the whole quiet limit is
            // indistinguishable from a hang, and the catalog cannot tell us
            // whether it is code for this CPU. Stop it and say why.
            if discBoot, !printed, Date().timeIntervalSince(lastOutput) > quietLimit {
                reason = "The disc's boot image ran for \(Int(quietLimit)) seconds before printing anything. It may not be code for this engine — Stop and try another medium."
                break
            }
            let idleSleep = speed.idleSleep
            if incoming.isEmpty, idleSleep > 0 {
                Thread.sleep(forTimeInterval: idleSleep)
            }
        }

        let tail = machine.takeOutput()
        if !tail.isEmpty {
            console.append(tail)
        }
        EngineLog.write("worker exit: \(reason ?? "stopped") cycles=\(machine.cycles)")

        // Publish the exit and fail any request that never reached the worker.
        // Both happen under the lock saveState uses, so a request cannot slip
        // in between the last slice and this cleanup and wait forever.
        lock.lock()
        let pendingCapture = captureRequest
        captureRequest = nil
        workerAlive = false
        lock.unlock()
        pendingCapture?.finish(.failure(SnapshotError.notRunning))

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

/// One in-flight save-state request. The worker finishes it exactly once,
/// even when the guest halts before the request is serviced.
private final class CaptureRequest {
    let name: String
    let directory: URL
    private let lock = NSLock()
    private var completion: ((Result<SnapshotSummary, Error>) -> Void)?

    init(name: String, directory: URL, completion: @escaping (Result<SnapshotSummary, Error>) -> Void) {
        self.name = name
        self.directory = directory
        self.completion = completion
    }

    func finish(_ result: Result<SnapshotSummary, Error>) {
        lock.lock()
        let handler = completion
        completion = nil
        lock.unlock()
        handler?(result)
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
