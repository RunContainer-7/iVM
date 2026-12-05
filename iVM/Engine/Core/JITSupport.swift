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
    /// True when executable pages can be created, i.e. a translator could run.
    static var isAvailable: Bool { probe() == nil }

    /// Why it is not available, in one line, or nil when it is.
    static var unavailableReason: String? { probe() }

    /// The short label the console shows.
    static var engineLabel: String {
        isAvailable ? "JIT" : "Interpreter"
    }

    /// The sentence shown when someone asks why.
    static var engineDetail: String {
        if let reason = probe() {
            return "JIT unavailable — \(reason). Running the interpreter instead, exactly like UTM SE."
        }
        return "Executable pages granted: this build could translate guest code to ARM64."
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
