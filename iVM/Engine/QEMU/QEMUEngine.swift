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

    func start() {
        guard thread == nil else { return }
        state = .starting
        prepareLog()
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

    private func makeArguments(qemuDirectory: URL) -> [String] {
        [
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
            "-boot", "menu=on",
            "-serial", "file:\(serialPath())",
        ]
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
        let url = Bundle.main.bundleURL.appendingPathComponent("qemu")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return url
    }

    /// q35 needs SeaBIOS and the standard VGA ROM. Checking first turns a
    /// QEMU exit() into a message the spike screen can show.
    private func missingFirmware(in directory: URL) -> String? {
        for name in ["bios-256k.bin", "vgabios-stdvga.bin"] {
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
