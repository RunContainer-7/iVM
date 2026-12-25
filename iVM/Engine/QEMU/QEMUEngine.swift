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

/// Runs UTM's QEMU x86_64 engine inside iVM, for the x86 engine spike.
///
/// iOS cannot fork or exec, so QEMU is a shared library called on a dedicated
/// thread. The engine is the UTM fork built as
/// `qemu-x86_64-softmmu.framework` (UTM SE's threaded interpreter, so no JIT
/// entitlement is needed for this first build).
///
/// QEMU has no Cocoa display here. It binds its own VNC server to loopback and
/// `QEMUSpikeView` draws that through iVM's RFB client. In-process QEMU can
/// only be launched once per app launch; UTM documents the same limit.
final class QEMUEngine: ObservableObject {
    /// QEMU cannot be launched twice in one process, so the engine is shared:
    /// leaving and reopening the spike screen reconnects to the running machine
    /// instead of calling qemu_init again.
    static let shared = QEMUEngine()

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

    @Published private(set) var state: State = .idle
    @Published private(set) var logPath = ""

    private typealias InitFunction = @convention(c) (
        Int32,
        UnsafeMutablePointer<UnsafePointer<CChar>?>?,
        UnsafeMutablePointer<UnsafePointer<CChar>?>?
    ) -> Int32
    private typealias VoidFunction = @convention(c) () -> Void

    private var thread: Thread?
    private var isoPath: String?
    private var diskPath: String?
    private var firmware: Firmware = .bios
    private var arguments: [String] = []
    private var argumentPointers: [UnsafeMutablePointer<CChar>] = []
    private var argumentVector: UnsafeMutablePointer<UnsafePointer<CChar>?>?
    private var environmentPointers: [UnsafeMutablePointer<CChar>] = []
    private var environmentVector: UnsafeMutablePointer<UnsafePointer<CChar>?>?

    /// The VNC display number; QEMU listens on 5900 + this.
    private let vncDisplay = 1
    private let logName = "qemu-spike.log"

    /// The pthread that runs QEMU, for the libc exit guard. The guard is
    /// registered once; later attempts keep the first thread id.
    fileprivate static var exitThread: pthread_t?
    private static var exitGuardInstalled = false

    private init() {}

    var hasStarted: Bool { thread != nil }

    // MARK: - Lifecycle

    /// Starts QEMU once per app launch. The media and firmware are read now,
    /// when the command line is built; a later call returns without effect.
    /// UEFI needs `uefiVars`, a writable copy of `edk2-i386-vars.fd`.
    func start(
        iso: URL? = nil,
        disk: URL? = nil,
        firmware: QEMUFirmware = .bios,
        uefiVars: URL? = nil
    ) {
        guard thread == nil else { return }
        isoPath = iso?.path
        diskPath = disk?.path
        state = .starting
        prepareLog()
        switch firmware {
        case .bios:
            self.firmware = .bios
        case .uefi:
            guard let uefiVars = uefiVars else {
                fail("the UEFI settings file is missing")
                return
            }
            self.firmware = .uefi(varsPath: uefiVars.path)
        }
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
        if let path = isoPath, !FileManager.default.fileExists(atPath: path) {
            return "the installer ISO is missing"
        }
        if let path = diskPath, !FileManager.default.fileExists(atPath: path) {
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
            isoPath: isoPath,
            diskPath: diskPath,
            firmware: firmware,
            vncDisplay: vncDisplay,
            serialPath: serialPath()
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
    /// With UEFI selected, the staged edk2 code image goes on pflash unit 0
    /// (read-only) and the writable settings file on unit 1, the pairing UTM
    /// gives an x86-64 machine. SeaBIOS is loaded from the board's own flash
    /// and needs neither drive.
    static func arguments(
        qemuDirectory: URL,
        isoPath: String?,
        diskPath: String?,
        firmware: Firmware = .bios,
        vncDisplay: Int,
        serialPath: String
    ) -> [String] {
        var arguments = [
            "qemu-system-x86_64",
            "-L", qemuDirectory.path,
            "-name", "iVM x86 engine spike",
            "-machine", "q35",
            "-accel", "tcg",
            "-cpu", "max",
            "-smp", "1",
            "-m", "512",
            "-display", "none",
            "-vnc", "127.0.0.1:\(vncDisplay)",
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
    /// message the spike screen can show.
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

    private func serialPath() -> String {
        documentsDirectory().appendingPathComponent("qemu-serial.log").path
    }

    private func documentsDirectory() -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    // MARK: - Logging

    /// QEMU reports every startup failure on stderr and can call exit() before
    /// the app can show anything. Redirect both streams to a file the spike
    /// screen can display, and line-buffer so the last line survives a crash.
    private func prepareLog() {
        let path = documentsDirectory().appendingPathComponent(logName).path
        logPath = path
        _ = FileManager.default.createFile(atPath: path, contents: nil)
        path.withCString { pointer in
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
