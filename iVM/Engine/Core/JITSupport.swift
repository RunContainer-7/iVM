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
/// The probe exercises the path it would really use: it writes a `ret`, seals
/// the page when the strategy needs it, and calls it. A page that cannot be
/// written is not a JIT, so it is not reported as one.
enum JITSupport {
    enum Diagnosis: Equatable {
        case available
        case refused(String)

        var isAvailable: Bool { self == .available }

        var sentence: String {
            switch self {
            case .available:
                return "The kernel allows executable pages. iVM compiles RISC-V blocks to ARM64 and runs them."
            case .refused(let reason):
                return "Executable memory is refused (\(reason)). iVM runs the interpreter instead, exactly like UTM SE. With StikDebug or a SideStore build that grants get-task-allow, tap Check again."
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

    static var canCreateExecutableMemory: Bool { diagnosis.isAvailable }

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

        // The instruction fetch must see the word just written; skipping this
        // can execute stale bytes (or SIGILL) on Apple silicon.
        ivm_icache_invalidate(code.pointer, MemoryLayout<UInt32>.size)

        typealias Function = @convention(c) () -> Void
        let function = unsafeBitCast(code.pointer, to: Function.self)
        function()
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
