import Combine
import Darwin
import Foundation

/// QEMU reports fatal startup errors with `exit()`, which would end the whole
/// app. UTM wraps the same call with a libc exit handler that ends only the
/// engine thread. `atexit_b` is Darwin's block form of that handler; this plain
/// form keeps the callback free of Swift captures.
private let qemuExitGuard: @convention(c) () -> Void = {
    guard let thread = QEMUEngine.exitThread, pthread_self() == thread else { return }
    QEMUEngine.shared.handleQEMUExit()
    pthread_exit(nil)
}

/// Runs UTM's QEMU x86_64 engine inside iVM.
///
/// iOS cannot fork or exec, so QEMU is a shared library called on a dedicated
/// thread. The engine is the UTM fork built as
/// `qemu-x86_64-softmmu.framework` (UTM SE's threaded interpreter, so no JIT
/// entitlement is needed).
///
/// QEMU has no Cocoa display here. It binds its own VNC server to loopback and
/// iVM draws that through its own RFB client: the spike screen and an x86-64
/// machine's console both do. In-process QEMU can only be launched once per
/// app launch; UTM documents the same limit.
final class QEMUEngine: ObservableObject {
    /// QEMU cannot be launched twice in one process, so the engine is shared:
    /// leaving and reopening a screen reconnects to the running machine
    /// instead of calling qemu_init again.
    static let shared = QEMUEngine()

    /// One start request: everything QEMU reads once at `qemu_init`. The test
    /// screen and a library machine both build one of these.
    struct Launch: Equatable {
        /// Passed to QEMU's `-name`, shown by VNC as the desktop name.
        var name: String = "iVM x86 engine spike"
        /// Guest RAM in MB. MachineSession checks it against the iOS memory
        /// budget before QEMU starts.
        var memoryMB: Int = 512
        var iso: URL?
        var disk: URL?
        var firmware: QEMUFirmware = .uefi
        /// Writable UEFI settings file (pflash unit 1). Nil with `.bios`.
        var uefiVars: URL?
        /// Where `qemu.log` and `qemu-serial.log` go. Nil keeps the test
        /// screen's files at the top of `Documents/`.
        var logDirectory: URL?
    }

    /// What QEMU boots with: SeaBIOS, or edk2 UEFI with its writable settings
    /// file. The UEFI case carries the settings path, so a UEFI start without
    /// one cannot be expressed.
    enum Firmware: Equatable {
        case bios
        case uefi(varsPath: String)
    }

    enum State: Equatable {
        case idle
        case starting
        case running
        case failed(String)
        case exited

        var label: String {
            switch self {
            case .idle: return "Not started"
            case .starting: return "Starting QEMU…"
            case .running: return "QEMU is running"
            case .failed(let why): return "Stopped: \(why)"
            case .exited: return "QEMU exited"
            }
        }

        var isRunning: Bool { self == .running }
    }

    /// Commands the human monitor accepts over the loopback socket. QEMU's
    /// monitor words are its own: HMP calls pause `stop` and resume `cont`.
    enum Control: String {
        case pause = "stop"
        case resume = "cont"
        case stop = "quit"
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var logPath = ""

    private typealias InitFunction = @convention(c) (
        Int32,
        UnsafeMutablePointer<UnsafePointer<CChar>?>?,
        UnsafeMutablePointer<UnsafePointer<CChar>?>?
    ) -> Int32
    private typealias VoidFunction = @convention(c) () -> Void

    private var thread: Thread?
    private var launch = Launch()
    private var firmware: Firmware = .bios
    private var arguments: [String] = []
    private var argumentPointers: [UnsafeMutablePointer<CChar>] = []
    private var argumentVector: UnsafeMutablePointer<UnsafePointer<CChar>?>?
    private var environmentPointers: [UnsafeMutablePointer<CChar>] = []
    private var environmentVector: UnsafeMutablePointer<UnsafePointer<CChar>?>?
    private var serialLogPath = ""

    /// The VNC display number; QEMU listens on 5900 + this.
    private let vncDisplay = 1
    /// The human monitor's loopback port: 5900 + display + 1. Pause, resume
    /// and stop are HMP commands sent over this socket.
    private let monitorPort = 5902
    private let logName = "qemu-spike.log"

    /// The pthread that runs QEMU, for the libc exit guard. The guard is
    /// registered once; later attempts keep the first thread id.
    fileprivate static var exitThread: pthread_t?
    private static var exitGuardInstalled = false

    /// Internal, not private, so a unit test can construct an engine of its
    /// own instead of sharing the one QEMU launch the app allows.
    init() {}

    var hasStarted: Bool { thread != nil }

    // MARK: - Lifecycle

    /// Starts QEMU once per app launch. The media, memory and firmware are read
    /// now, when the command line is built; a later call returns without effect.
    /// UEFI needs `launch.uefiVars`, a writable copy of `edk2-i386-vars.fd`;
    /// the bundled template is copied there first if the file is missing or
    /// empty, so boot entries survive between launches.
    func start(_ launch: Launch) {
        guard thread == nil else { return }
        self.launch = launch
        state = .starting
        prepareLog(directory: launch.logDirectory)
        // UTM points TMPDIR at the app container before qemu_init; QEMU and
        // its GLib dependencies use it for scratch files.
        setenv("TMPDIR", NSTemporaryDirectory(), 1)

        guard let framework = frameworkBinary() else {
            fail("qemu-x86_64-softmmu.framework is not in this build")
            return
        }
        guard let qemuDirectory = qemuDataDirectory() else {
            fail("the qemu firmware folder is not in this build")
            return
        }
        switch launch.firmware {
        case .bios:
            self.firmware = .bios
        case .uefi:
            guard let uefiVars = launch.uefiVars else {
                fail("the UEFI settings file is missing")
                return
            }
            do {
                try QEMUSpikeMedia.makeVarsStore(at: uefiVars, template: QEMUEngine.varsTemplateURL)
            } catch {
                let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                fail("the UEFI settings file could not be made: \(reason)")
                return
            }
            self.firmware = .uefi(varsPath: uefiVars.path)
        }
        // Firmware is set first: the check below reads the files for the
        // chosen mode, and UEFI needs two edk2 files SeaBIOS does not.
        if let missing = missingFirmware(in: qemuDirectory) {
            fail("missing firmware: \(missing)")
            return
        }
        if let missing = missingMedia() {
            fail(missing)
            return
        }

        // UTM loads QEMU with RTLD_LOCAL and default (lazy) binding. RTLD_NOW
        // would resolve optional backend symbols that are only used when a
        // display or audio plugin is active.
        guard let handle = dlopen(framework.path, RTLD_LOCAL) else {
            var why = "dlopen failed"
            if let error = dlerror() {
                why = String(cString: error)
            }
            fail(why)
            return
        }
        guard let initSymbol = dlsym(handle, "qemu_init"),
              let loopSymbol = dlsym(handle, "qemu_main_loop"),
              let cleanupSymbol = dlsym(handle, "qemu_cleanup") else {
            fail("the engine does not export qemu_init / qemu_main_loop / qemu_cleanup")
            return
        }

        let initFunction = unsafeBitCast(initSymbol, to: InitFunction.self)
        let loopFunction = unsafeBitCast(loopSymbol, to: VoidFunction.self)
        let cleanupFunction = unsafeBitCast(cleanupSymbol, to: VoidFunction.self)

        arguments = makeArguments(qemuDirectory: qemuDirectory)
        log("engine: \(framework.path)")
        log("qemu: \(arguments.joined(separator: " "))")

        let thread = Thread { [weak self] in
            guard let self = self else { return }
            self.run(
                initFunction: initFunction,
                loopFunction: loopFunction,
                cleanupFunction: cleanupFunction
            )
        }
        thread.name = "ivm.qemu"
        // UTM runs the engine at user-interactive priority; TCI needs the CPU
        // more than the UI thread does.
        thread.qualityOfService = .userInteractive
        thread.stackSize = 8 * 1024 * 1024
        self.thread = thread
        thread.start()
    }

    /// The test screen's short form: 512 MB, its own log files, and the
    /// working folder it has always used.
    func start(
        iso: URL? = nil,
        disk: URL? = nil,
        firmware: QEMUFirmware = .bios,
        uefiVars: URL? = nil
    ) {
        start(Launch(
            name: "iVM x86 engine spike",
            memoryMB: 512,
            iso: iso,
            disk: disk,
            firmware: firmware,
            uefiVars: uefiVars,
            logDirectory: nil
        ))
    }

    /// Sends an HMP command over the monitor's loopback socket, off the main
    /// thread. A connection is retried briefly so a tap during startup is not
    /// lost before the monitor socket is listening.
    /// `completion` is called on the main queue with true once the command was
    /// written to the monitor socket, or false when no socket answered. The
    /// session uses it so a failed Pause or Resume is not shown as done.
    func send(_ control: Control, completion: ((Bool) -> Void)? = nil) {
        let port = UInt16(monitorPort)
        let payload = Array(QEMUEngine.monitorCommand(control).utf8)
        log("monitor: \(control.rawValue)")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var connectedFD: Int32 = -1
            for _ in 0..<10 {
                let fd = socket(AF_INET, SOCK_STREAM, 0)
                if fd < 0 { break }
                var address = sockaddr_in()
                address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                address.sin_family = sa_family_t(AF_INET)
                address.sin_port = port.bigEndian
                address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
                let result = withUnsafePointer(to: &address) { pointer -> Int32 in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                        connect(fd, socketAddress, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                if result == 0 {
                    connectedFD = fd
                    break
                }
                close(fd)
                usleep(150_000)
            }
            guard connectedFD >= 0 else {
                self?.log("monitor: no answer on 127.0.0.1:\(port)")
                if let completion = completion {
                    DispatchQueue.main.async { completion(false) }
                }
                return
            }
            // A closed monitor socket must not raise SIGPIPE and end iVM.
            var noSigPipe: Int32 = 1
            setsockopt(connectedFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            var timeout = timeval(tv_sec: 1, tv_usec: 0)
            setsockopt(connectedFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            // Darwin.send is qualified: this type has its own `send(_:)` for
            // monitor commands, and an unqualified call would resolve to it.
            payload.withUnsafeBytes { bytes in
                _ = Darwin.send(connectedFD, bytes.baseAddress, bytes.count, 0)
            }
            var reply = [UInt8](repeating: 0, count: 1024)
            reply.withUnsafeMutableBytes { bytes in
                _ = recv(connectedFD, bytes.baseAddress, bytes.count, 0)
            }
            close(connectedFD)
            if let completion = completion {
                DispatchQueue.main.async { completion(true) }
            }
        }
    }

    func pause(completion: ((Bool) -> Void)? = nil) { send(.pause, completion: completion) }
    func resume(completion: ((Bool) -> Void)? = nil) { send(.resume, completion: completion) }
    func stop(completion: ((Bool) -> Void)? = nil) { send(.stop, completion: completion) }

    /// The line written to QEMU's monitor for a control, in one testable place.
    static func monitorCommand(_ control: Control) -> String {
        control.rawValue + "\n"
    }

    /// The local VNC endpoint QEMU exposes. iVM's RFB client connects to it.
    var target: RemoteTarget {
        var configuration = RemoteConfiguration()
        configuration.host = "127.0.0.1"
        configuration.port = 5900 + vncDisplay
        configuration.viewOnly = false
        return RemoteTarget(configuration: configuration, password: "")
    }

    func logTail(maxBytes: Int = 24_000) -> String {
        guard !logPath.isEmpty,
              let data = try? Data(contentsOf: URL(fileURLWithPath: logPath)) else { return "" }
        return String(decoding: data.suffix(maxBytes), as: UTF8.self)
    }

    // MARK: - The QEMU thread

    private func run(
        initFunction: InitFunction,
        loopFunction: VoidFunction,
        cleanupFunction: VoidFunction
    ) {
        guard let vector = makeArgumentVector() else {
            DispatchQueue.main.async {
                self.state = .failed("could not build the QEMU arguments")
            }
            return
        }
        guard let environment = makeEnvironmentVector() else {
            DispatchQueue.main.async {
                self.state = .failed("could not build the QEMU environment")
            }
            return
        }
        installExitGuard()
        let result = initFunction(Int32(arguments.count), vector, environment)
        log("qemu_init returned \(result)")
        guard result == 0 else {
            DispatchQueue.main.async {
                self.state = .failed("qemu_init returned \(result)")
            }
            return
        }
        // The VNC server exists once qemu_init has returned; only now is the
        // engine ready for the RFB client.
        DispatchQueue.main.async {
            self.state = .running
        }
        loopFunction()
        log("qemu_main_loop returned")
        cleanupFunction()
        DispatchQueue.main.async {
            self.state = .exited
        }
    }

    /// Register once, on the engine thread, before QEMU can call exit(). The
    /// handler ignores every other thread, so a normal app exit is unchanged.
    private func installExitGuard() {
        QEMUEngine.exitThread = pthread_self()
        guard !QEMUEngine.exitGuardInstalled else { return }
        QEMUEngine.exitGuardInstalled = true
        if atexit(qemuExitGuard) != 0 {
            log("warning: the QEMU exit guard is not installed")
        }
    }

    /// Called by the exit guard on the engine thread, before that thread ends.
    fileprivate func handleQEMUExit() {
        log("QEMU called exit() on the engine thread; keeping iVM alive")
        DispatchQueue.main.async { [weak self] in
            self?.state = .failed("QEMU called exit()")
        }
    }

    /// Why an attached medium cannot be opened, checked before QEMU runs so a
    /// missing file is a message instead of QEMU's exit().
    private func missingMedia() -> String? {
        if let url = launch.iso, !FileManager.default.fileExists(atPath: url.path) {
            return "the installer ISO is missing"
        }
        if let url = launch.disk, !FileManager.default.fileExists(atPath: url.path) {
            return "the virtual disk is missing"
        }
        if case .uefi(let varsPath) = firmware, !FileManager.default.fileExists(atPath: varsPath) {
            return "the UEFI settings file is missing"
        }
        return nil
    }

    private func makeArguments(qemuDirectory: URL) -> [String] {
        QEMUEngine.arguments(
            qemuDirectory: qemuDirectory,
            name: launch.name,
            memoryMB: launch.memoryMB,
            isoPath: launch.iso?.path,
            diskPath: launch.disk?.path,
            firmware: firmware,
            vncDisplay: vncDisplay,
            monitorPort: monitorPort,
            serialPath: serialLogPath
        )
    }

    /// The QEMU command line, in one testable place.
    ///
    /// The drives use the layout UTM gives a q35 machine: the board's AHCI
    /// controller offers two IDE buses, so the CD sits alone on `ide.0` and
    /// the hard disk alone on `ide.1`. The CD is a read-only raw drive named
    /// `driveCD`; the disk is a writable raw drive named `driveDisk`. Raw is
    /// named explicitly so QEMU does not probe the file or restrict block 0.
    ///
    /// With an ISO attached the boot flag is `once=d,menu=on`. SeaBIOS reads
    /// it: the first boot comes from the CD, and a later boot uses the default
    /// order, hard disk first, so an installer that reboots lands on the disk
    /// it just wrote. OVMF ignores QEMU's legacy `-boot` order and keeps its
    /// own in `efivars.fd`: the CD is tried on a blank disk, while an OS
    /// already installed boots first until Esc opens the UEFI boot manager.
    /// `menu=on` keeps the SeaBIOS menu on Esc.
    ///
    /// No NIC is added (`-nic none`), so the guest has no network and the
    /// firmware has no PXE entry to try.
    ///
    /// The human monitor listens on loopback only (`-monitor tcp:…`), so iVM
    /// can pause, resume and stop the guest with HMP commands. The VNC server
    /// is loopback too.
    ///
    /// With UEFI selected, the staged edk2 code image goes on pflash unit 0
    /// (read-only) and the writable settings file on unit 1, the pairing UTM
    /// gives an x86-64 machine. SeaBIOS is loaded from the board's own flash
    /// and needs neither drive.
    static func arguments(
        qemuDirectory: URL,
        name: String = "iVM x86 engine spike",
        memoryMB: Int = 512,
        isoPath: String?,
        diskPath: String?,
        firmware: Firmware = .bios,
        vncDisplay: Int,
        monitorPort: Int = 5902,
        serialPath: String
    ) -> [String] {
        var arguments = [
            "qemu-system-x86_64",
            "-L", qemuDirectory.path,
            "-name", name,
            "-machine", "q35",
            "-accel", "tcg",
            "-cpu", "max",
            "-smp", "1",
            "-m", "\(memoryMB)",
            "-display", "none",
            "-vnc", "127.0.0.1:\(vncDisplay)",
            "-monitor", "tcp:127.0.0.1:\(monitorPort),server=on,wait=off",
            "-nic", "none",
        ]
        if case .uefi(let varsPath) = firmware {
            let code = qemuDirectory.appendingPathComponent("edk2-x86_64-code.fd").path
            arguments += ["-drive", "if=pflash,format=raw,unit=0,file=\(code),readonly=on"]
            arguments += ["-drive", "if=pflash,format=raw,unit=1,file=\(varsPath)"]
        }
        if let isoPath = isoPath {
            arguments += ["-device", "ide-cd,bus=ide.0,drive=driveCD"]
            arguments += [
                "-drive",
                "file=\(isoPath),if=none,id=driveCD,media=cdrom,format=raw,readonly=on",
            ]
        }
        if let diskPath = diskPath {
            arguments += ["-device", "ide-hd,bus=ide.1,drive=driveDisk"]
            arguments += [
                "-drive",
                "file=\(diskPath),if=none,id=driveDisk,media=disk,format=raw",
            ]
        }
        arguments += [
            "-boot", isoPath != nil ? "once=d,menu=on" : "menu=on",
            "-serial", "file:\(serialPath)",
        ]
        return arguments
    }

    private func makeArgumentVector() -> UnsafeMutablePointer<UnsafePointer<CChar>?>? {
        argumentVector = QEMUEngine.makeStringVector(arguments, storage: &argumentPointers)
        return argumentVector
    }

    /// Darwin's Swift module does not surface `_NSGetEnviron` here, so the
    /// environment is rebuilt from the values the app already has.
    private func makeEnvironmentVector() -> UnsafeMutablePointer<UnsafePointer<CChar>?>? {
        let pairs = ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" }
        environmentVector = QEMUEngine.makeStringVector(pairs, storage: &environmentPointers)
        return environmentVector
    }

    /// QEMU keeps the pointers for the process lifetime, so the strings are
    /// duplicated and held by the engine instead of pointing at Swift temporaries.
    private static func makeStringVector(
        _ values: [String],
        storage: inout [UnsafeMutablePointer<CChar>]
    ) -> UnsafeMutablePointer<UnsafePointer<CChar>?>? {
        let vector = UnsafeMutablePointer<UnsafePointer<CChar>?>.allocate(capacity: values.count + 1)
        var copies: [UnsafeMutablePointer<CChar>] = []
        for (index, value) in values.enumerated() {
            guard let copy = value.withCString({ strdup($0) }) else {
                vector.deallocate()
                copies.forEach { free($0) }
                return nil
            }
            copies.append(copy)
            vector[index] = UnsafePointer(copy)
        }
        vector[values.count] = nil
        storage = copies
        return vector
    }

    // MARK: - Paths

    private func frameworkBinary() -> URL? {
        let url = Bundle.main.bundleURL
            .appendingPathComponent("Frameworks/qemu-x86_64-softmmu.framework/qemu-x86_64-softmmu")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func qemuDataDirectory() -> URL? {
        let url = QEMUEngine.resourcesDirectory
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return url
    }

    /// Files the chosen firmware reads from the QEMU data folder. Both modes
    /// load the standard VGA ROM; SeaBIOS needs `bios-256k.bin`, while UEFI
    /// needs the edk2 code image and the vars template that becomes
    /// `efivars.fd` on first use. Checking first turns a QEMU exit() into a
    /// message the screen can show.
    private func missingFirmware(in directory: URL) -> String? {
        let names: [String]
        switch firmware {
        case .bios:
            names = ["bios-256k.bin", "vgabios-stdvga.bin"]
        case .uefi:
            names = ["edk2-x86_64-code.fd", "edk2-i386-vars.fd", "vgabios-stdvga.bin"]
        }
        for name in names {
            if !FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) {
                return name
            }
        }
        return nil
    }

    private func documentsDirectory() -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    // MARK: - Logging

    /// QEMU reports every startup failure on stderr and can call exit() before
    /// the app can show anything. Redirect both streams to a file the screen
    /// can display, and line-buffer so the last line survives a crash.
    ///
    /// The test screen keeps its files beside `ivm-engine.log` in
    /// `Documents/`; a library machine passes its own folder.
    private func prepareLog(directory: URL?) {
        let url: URL
        if let directory = directory {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            url = directory.appendingPathComponent("qemu.log")
            serialLogPath = directory.appendingPathComponent("qemu-serial.log").path
        } else {
            url = documentsDirectory().appendingPathComponent(logName)
            serialLogPath = documentsDirectory().appendingPathComponent("qemu-serial.log").path
        }
        logPath = url.path
        _ = FileManager.default.createFile(atPath: url.path, contents: nil)
        url.path.withCString { pointer in
            _ = freopen(pointer, "a", stdout)
            _ = freopen(pointer, "a", stderr)
        }
        // 1 is _IOLBF on Darwin; using the macro name trips older SDK
        // importers that do not surface stdio's buffering constants.
        setvbuf(stdout, nil, 1, 0)
        setvbuf(stderr, nil, 1, 0)
    }

    private func fail(_ message: String) {
        log("failed: \(message)")
        DispatchQueue.main.async {
            self.state = .failed(message)
        }
    }

    private func log(_ message: String) {
        let line = "[ivm] \(message)\n"
        line.withCString { pointer in
            fputs(pointer, stderr)
        }
    }
}

extension QEMUEngine {
    /// Where the device build stages QEMU's firmware folder: `qemu` at the
    /// app's bundle root, copied there by the "Stage QEMU engine" build script.
    static var resourcesDirectory: URL {
        Bundle.main.bundleURL.appendingPathComponent("qemu")
    }

    /// The bundled edk2 variable template that becomes `efivars.fd` on first
    /// use.
    static var varsTemplateURL: URL {
        resourcesDirectory.appendingPathComponent("edk2-i386-vars.fd")
    }
}
