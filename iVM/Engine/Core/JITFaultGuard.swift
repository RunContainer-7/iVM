import Foundation

/// Swift side of the C signal guard. The C file owns the handlers so the
/// fault path uses only async-signal-safe calls and a `setjmp` buffer that
/// stays valid while generated ARM64 runs.
enum JITFaultGuard {
    typealias Function = @convention(c) (
        UnsafeMutablePointer<UInt32>,
        UInt32,
        UnsafeMutableRawPointer
    ) -> UInt32

    private static let lock = NSLock()
    private static var installed = false
    /// Runs once, thread-safely, before the first block is called.
    private static let ready: Bool = install()

    /// Installs the process signal handlers and opens the engine log once.
    @discardableResult
    static func install() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if installed { return true }
        let ok = EngineLog.fileURL.path.withCString { ivm_jit_guard_install($0) } != 0
        installed = ok
        return ok
    }

    /// Writes a line without taking `EngineLog`'s lock, so it is safe from an
    /// uncaught-exception handler.
    static func log(_ message: String) {
        let line = message.hasSuffix("\n") ? message : message + "\n"
        line.withCString { ivm_jit_guard_log($0) }
    }

    /// Runs one translated block. `fault` is 0 when the block returned, or the
    /// signal number that interrupted it; `nextPC` is then unchanged.
    static func call(
        _ function: Function,
        state: UnsafeMutablePointer<UInt32>,
        ramSize: UInt32,
        ram: UnsafeMutableRawPointer
    ) -> (nextPC: UInt32, fault: Int32) {
        _ = ready
        var next: UInt32 = 0
        let fault = ivm_jit_guard_call(function, state, ramSize, ram, &next)
        return (next, fault)
    }
}
