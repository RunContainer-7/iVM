import Foundation

/// Whether this process may create and run executable memory.
///
/// On a stock iPhone the kernel refuses a writable executable page. Two things
/// lift that: the `dynamic-codesigning` entitlement (Apple grants it rarely),
/// or a debugger-attached process with `get-task-allow` — which is exactly what
/// StikDebug and SideStore's "Enable JIT" do. iVM asks the kernel instead of
/// assuming, and the answer decides whether the ARM64 translator runs.
///
/// Probed in order, cheapest first:
///
///  1. a plain read-write-execute anonymous page,
///  2. the same with `MAP_JIT` (for entitlements that require it),
///  3. a writable page turned executable with `mprotect`.
///
/// A refusal is cached; `refresh()` re-asks, so enabling JIT in StikDebug and
/// returning to iVM can turn the translator on without reinstalling.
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

    static var diagnosis: Diagnosis {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cached { return cached }
        let result = probe()
        cached = result
        return result
    }

    static var canCreateExecutableMemory: Bool { diagnosis.isAvailable }

    /// The line under the console: what actually runs the guest.
    static var interpreterLabel: String {
        canCreateExecutableMemory ? "Interpreter · JIT available" : "Interpreter (no JIT)"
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

    /// Allocates one executable page for generated code.
    static func mapExecutable(size: Int) -> UnsafeMutableRawPointer? {
        if let page = map(size: size, flags: MAP_PRIVATE | MAP_ANON) { return page }
        if let page = map(size: size, flags: MAP_PRIVATE | MAP_ANON | 0x800) { return page }
        guard let page = map(size: size, flags: MAP_PRIVATE | MAP_ANON, protections: PROT_READ | PROT_WRITE) else {
            return nil
        }
        guard mprotect(page, size, PROT_READ | PROT_EXEC) == 0 else {
            munmap(page, size)
            return nil
        }
        return page
    }

    // MARK: - Probe

    private static var cached: Diagnosis?
    private static let lock = NSLock()

    private static func probe() -> Diagnosis {
        if let page = mapExecutable(size: 4096) {
            munmap(page, 4096)
            return .available
        }
        return .refused(errnoText())
    }

    private static func map(
        size: Int,
        flags: Int32,
        protections: Int32 = PROT_READ | PROT_WRITE | PROT_EXEC
    ) -> UnsafeMutableRawPointer? {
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
