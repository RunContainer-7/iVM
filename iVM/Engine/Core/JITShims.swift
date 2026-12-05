import Foundation

/// `sys_icache_invalidate` lives in libSystem's `OSCacheControl.h`, which Swift
/// does not import on iOS. Generated code must be visible to the instruction
/// fetch before it runs, so the C symbol is declared directly.
@_silgen_name("sys_icache_invalidate")
func ivm_icache_invalidate(_ start: UnsafeMutableRawPointer, _ length: Int)
