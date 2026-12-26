import Foundation

/// Whether a machine's RAM fits in what iOS will let this app allocate.
///
/// Guest RAM is one Swift array. Asking for more memory than the process may
/// hold does not throw an error: iOS terminates the app. Checking the
/// remaining process budget before the allocation turns that kill into a
/// message that names the setting to lower.
enum MemoryBudget {
    /// Bytes the app may still allocate before iOS terminates it, or nil when
    /// there is no limit to read (the simulator reports none, and a process
    /// already over its limit reports 0).
    static var availableBytes: Int? {
        let available = ivm_proc_available_memory()
        return available > 0 ? available : nil
    }

    /// Room kept for the worker, the console, code pages and image copies
    /// made while starting. The RAM figure alone is not the whole footprint.
    static let headroomBytes = 32 * 1024 * 1024

    /// How much RAM was asked for and how much iOS allows after headroom, or
    /// nil when the request fits (or there is no limit to read).
    private static func shortfall(requestedBytes: Int, availableBytes: Int?) -> (requestedMB: Int, usableMB: Int)? {
        guard let availableBytes = availableBytes else { return nil }
        guard requestedBytes + headroomBytes > availableBytes else { return nil }
        let requestedMB = (requestedBytes + 1024 * 1024 - 1) / (1024 * 1024)
        let usableMB = max(0, availableBytes - headroomBytes) / (1024 * 1024)
        return (requestedMB, usableMB)
    }

    /// A reason not to start the machine, or nil when its RAM fits. The range
    /// and step depend on the architecture: 32–512 MB for RV32, 512–4096 MB
    /// for an x86-64 QEMU machine.
    static func refusalMessage(
        requestedBytes: Int,
        availableBytes: Int?,
        range: ClosedRange<Int> = MachineSpec.memoryRange,
        step: Int = MachineSpec.memoryStep
    ) -> String? {
        guard let short = shortfall(requestedBytes: requestedBytes, availableBytes: availableBytes) else { return nil }
        return "This machine asks for \(short.requestedMB) MB of RAM, but iOS lets iVM use about \(short.usableMB) MB more right now. Open Settings → Hardware, lower RAM, and start again. RAM can be set from \(range.lowerBound) to \(range.upperBound) MB in \(step) MB steps."
    }

    /// The restore path cannot ask for less RAM: a saved state needs the RAM
    /// it was written with. Say to free memory instead of pointing at the
    /// Hardware setting.
    static func restoreRefusalMessage(requestedBytes: Int, availableBytes: Int?) -> String? {
        guard let short = shortfall(requestedBytes: requestedBytes, availableBytes: availableBytes) else { return nil }
        return "This saved state needs \(short.requestedMB) MB of RAM, but iOS lets iVM use about \(short.usableMB) MB more right now. Close other apps to free memory, then tap Restore again."
    }

    /// How much memory the phone has, for the hardware pages.
    static var deviceMemoryText: String {
        let gigabytes = Double(ProcessInfo.processInfo.physicalMemory) / (1024 * 1024 * 1024)
        let rounded = (gigabytes * 10).rounded() / 10
        if rounded == rounded.rounded() {
            return String(format: "%.0f GB", rounded)
        }
        return String(format: "%.1f GB", rounded)
    }
}
