import Foundation

/// `sys_icache_invalidate` lives in libSystem's `OSCacheControl.h`, which Swift
/// does not import on iOS. Generated code must be visible to the instruction
/// fetch before it runs, so the C symbol is declared directly.
@_silgen_name("sys_icache_invalidate")
func ivm_icache_invalidate(_ start: UnsafeMutableRawPointer, _ length: Int)

/// `os_proc_available_memory` lives in libSystem's `os/proc.h`, which the
/// Darwin module map does not export to Swift. It returns the bytes the app
/// may still allocate before iOS terminates it, or 0 when there is no limit
/// to read (the simulator has none).
@_silgen_name("os_proc_available_memory")
func ivm_proc_available_memory() -> Int
