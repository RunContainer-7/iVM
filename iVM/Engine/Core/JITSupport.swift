import Foundation

/// Whether this process may create and run executable memory.
///
/// On a stock iPhone the kernel refuses a writable executable page. Two things
/// lift that: the `dynamic-codesigning` entitlement (Apple grants it rarely),
/// or a debugger-attached process with `get-task-allow` — which is exactly what
/// StikDebug and SideStore's "Enable JIT" do. iVM asks the kernel instead of
/// assuming, and the answer decides whether the ARM64 translator runs.
///
/// Two mappings can work, and they differ in whether code can be written after
/// the page is executable:
///
///  1. a plain read-write-execute anonymous page, writable while it runs,
///  2. a read-write page that is sealed with `mprotect` once the code is in it.
///
/// The probe exercises the path it would really use: it writes a `ret` and
/// seals the page when the strategy needs it. It deliberately does not jump
/// into the page: the probe runs from UI code, and a device that grants the
/// mapping but faults on the first call would crash the app just for opening
/// About. Executing generated code is the engine's job, tested in CI.
enum JITSupport {
    enum Diagnosis: Equatable {
        case available
        case refused(String)
        /// The system itself blocks the translator this app uses, so no
        /// entitlement or JIT enabler can make it work.
        case blockedBySystem(String)

        var isAvailable: Bool { self == .available }

        var sentence: String {
            switch self {
            case .available:
                return "The kernel allows executable pages. iVM compiles RISC-V blocks to ARM64 and runs them."
            case .refused(let reason):
                return "Executable memory is refused (\(reason)). iVM runs the interpreter instead, exactly like UTM SE. With StikDebug or a SideStore build that grants get-task-allow, tap Check again."
            case .blockedBySystem(let reason):
                return "\(reason) iVM runs the interpreter instead, exactly like UTM SE. No entitlement or JIT enabler changes this."
            }
        }
    }

    /// A page the translator can write into. `needsSeal` pages are read-write
    /// only and must be passed to `seal` before the block is executed.
    struct CodePage {
        let pointer: UnsafeMutableRawPointer
        let needsSeal: Bool
    }

    static var diagnosis: Diagnosis {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cached { return cached }
        let result = probe()
        cached = result
        return result
    }

    private static let isSimulator: Bool = {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }()

    /// Why the translator is unsafe on this system, or nil when the probe can
    /// be trusted.
    ///
    /// The translator writes ARM64 into an anonymous page and flips it to
    /// executable with `mprotect`. iOS 18.4 stopped allowing that flip for
    /// third-party apps, even with `get-task-allow`. On iOS 26 the flip can
    /// even report success and the first block still faults, which ends the
    /// app the moment a machine boots. A JIT page on those systems needs a
    /// per-page handshake with an attached debugger (the StikJIT protocol);
    /// iVM does not speak it yet, so the interpreter is the only engine that
    /// cannot crash here. The simulator runs on the macOS kernel and is not
    /// affected — which is why the unit tests can still exercise the JIT.
    static func systemRefusal(version: OperatingSystemVersion, isSimulator: Bool) -> String? {
        guard !isSimulator else { return nil }
        let blocked = version.majorVersion > 18
            || (version.majorVersion == 18 && version.minorVersion >= 4)
        guard blocked else { return nil }
        let name = version.patchVersion == 0
            ? "iOS \(version.majorVersion).\(version.minorVersion)"
            : "iOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        return "\(name) does not let iVM run the ARM64 translator safely: executable pages are blocked or fault when executed, so the app could close the moment a machine boots."
    }

    static var canCreateExecutableMemory: Bool { diagnosis.isAvailable }

    /// The last answer, without asking the kernel. UI that merely displays the
    /// state must not run a probe (or any generated code) while it draws.
    static var lastDiagnosis: Diagnosis? {
        lock.lock()
        defer { lock.unlock() }
        return cached
    }

    /// The sentence shown when the engine strip is tapped.
    static var engineDetail: String { diagnosis.sentence }

    /// Re-asks the kernel. Call after the user enables JIT elsewhere.
    @discardableResult
    static func refresh() -> Bool {
        lock.lock()
        cached = nil
        lock.unlock()
        return canCreateExecutableMemory
    }

    /// Allocates one page for generated code: plain RWX when the kernel allows
    /// it, otherwise RW with `needsSeal` set.
    static func allocateCodePage(size: Int) -> CodePage? {
        if let page = map(size: size, protections: PROT_READ | PROT_WRITE | PROT_EXEC) {
            return CodePage(pointer: page, needsSeal: false)
        }
        if let page = map(size: size, protections: PROT_READ | PROT_WRITE) {
            return CodePage(pointer: page, needsSeal: true)
        }
        return nil
    }

    /// A read-write page, exposed so the sealing path can be tested on a host
    /// where plain RWX would succeed.
    static func mapReadWrite(size: Int) -> UnsafeMutableRawPointer? {
        map(size: size, protections: PROT_READ | PROT_WRITE)
    }

    /// Makes written code executable. Returns false and leaves the page
    /// unmapped by the caller on failure.
    static func seal(_ page: UnsafeMutableRawPointer, size: Int) -> Bool {
        mprotect(page, size, PROT_READ | PROT_EXEC) == 0
    }

    static func release(_ page: UnsafeMutableRawPointer, size: Int) {
        munmap(page, size)
    }

    // MARK: - Probe

    private static var cached: Diagnosis?
    private static let lock = NSLock()
    private static let probeSize = 4096

    private static func probe() -> Diagnosis {
        if let refusal = systemRefusal(
            version: ProcessInfo.processInfo.operatingSystemVersion,
            isSimulator: isSimulator
        ) {
            return .blockedBySystem(refusal)
        }
        guard let code = allocateCodePage(size: probeSize) else {
            return .refused(errnoText())
        }
        defer { release(code.pointer, size: probeSize) }

        // A real ARM64 `ret`. If the page cannot be written, the probe stops
        // before it would ever be executed.
        code.pointer.assumingMemoryBound(to: UInt32.self)[0] = ARM64.ret

        if code.needsSeal, !seal(code.pointer, size: probeSize) {
            return .refused(errnoText())
        }

        // Read the word back: a page that accepted the mapping but silently
        // dropped the write is not usable either.
        guard code.pointer.assumingMemoryBound(to: UInt32.self)[0] == ARM64.ret else {
            return .refused("the executable page did not keep the code written to it")
        }
        return .available
    }

    private static func map(size: Int, protections: Int32) -> UnsafeMutableRawPointer? {
        let flags = MAP_PRIVATE | MAP_ANON
        guard let pointer = mmap(nil, size, protections, flags, -1, 0) else {
            return nil
        }
        // mmap reports failure as MAP_FAILED, which is -1 as a pointer.
        if Int(bitPattern: pointer) == -1 { return nil }
        return pointer
    }

    private static func errnoText() -> String {
        let code = errno
        let text = String(cString: strerror(code))
        return text.isEmpty ? "errno \(code)" : "\(text), errno \(code)"
    }
}
