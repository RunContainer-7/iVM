import Foundation

/// Whether this process may create executable memory.
///
/// iOS does not let an ordinary app map a page it can both write and execute:
/// that needs the `dynamic-codesigning` entitlement, which Apple grants to
/// specific use cases, or a jailbreak, or a debugger-attached process. UTM's
/// full build depends on one of those; UTM SE exists because it cannot.
///
/// iVM asks the kernel instead of assuming. The probe is a real `mmap` with
/// `PROT_EXEC`; when it fails the answer is an interpreter, and the UI says so
/// rather than quietly running slowly.
enum JITSupport {
    /// True when the kernel will hand out executable pages, i.e. a translator
    /// *could* exist here. Separate from whether one does: 0.2.x ships no code
    /// generator, so this must never be rendered as "running JIT".
    static var canCreateExecutableMemory: Bool { probe() == nil }

    /// Why it cannot, in one line, or nil when it can.
    static var unavailableReason: String? { probe() }

    /// What is actually executing the guest, in the console's words.
    static var interpreterLabel: String {
        canCreateExecutableMemory ? "Interpreter · JIT capable" : "Interpreter (no JIT)"
    }

    /// The sentence shown when someone taps the engine strip.
    static var engineDetail: String {
        if let reason = probe() {
            return "JIT unavailable — \(reason). The interpreter runs instead, exactly like UTM SE."
        }
        return "The kernel allows executable pages here, so a translator could run on this device. No translator ships in 0.2.x, so the interpreter still does the work."
    }

    // MARK: - Probe

    private static var cached: String??
    private static let lock = NSLock()

    /// Returns nil when executable memory works, or the reason it does not.
    private static func probe() -> String? {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cached { return cached }
        let result = performProbe()
        cached = result
        return result
    }

    private static func performProbe() -> String? {
        let size = 4096
        let mapJIT: Int32 = 0x800 // MAP_JIT, from Darwin's mman.h

        guard let writable = mmap(nil, size, PROT_READ | PROT_WRITE | PROT_EXEC,
                                  MAP_PRIVATE | MAP_ANON | mapJIT, -1, 0),
              writable != UnsafeMutableRawPointer(bitPattern: -1) else {
            return "the kernel refused a writable executable page (\(errnoText()))"
        }
        munmap(writable, size)

        // A writable+executable page is necessary but not sufficient, so also
        // ask for a plain read+execute mapping. If either is refused, the app
        // cannot run generated code, and claiming otherwise would be a lie.
        guard let executable = mmap(nil, size, PROT_READ | PROT_EXEC,
                                    MAP_PRIVATE | MAP_ANON, -1, 0),
              executable != UnsafeMutableRawPointer(bitPattern: -1) else {
            return "the kernel refused an executable mapping (\(errnoText()))"
        }
        munmap(executable, size)
        return nil
    }

    private static func errnoText() -> String {
        let code = errno
        let text = String(cString: strerror(code))
        return text.isEmpty ? "errno \(code)" : "\(text), errno \(code)"
    }
}
