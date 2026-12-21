#ifndef IVM_JIT_FAULT_GUARD_H
#define IVM_JIT_FAULT_GUARD_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Installs process signal handlers once. Returns 1 when SIGSEGV is handled.
/// `log_path` (UTF-8, may be NULL) receives a short line for any fatal signal
/// and for a fault inside generated code.
int ivm_jit_guard_install(const char *log_path);

/// Writes one NUL-terminated line to the crash log from a context where Swift
/// locks are not safe (for example an uncaught exception handler). Does
/// nothing when the log is not open.
void ivm_jit_guard_log(const char *message);

typedef uint32_t (*ivm_jit_function)(uint32_t * _Nonnull state, uint32_t ram_size, void * _Nonnull ram);

/// Runs generated ARM64 code under the fault guard. Returns 0 when the block
/// returned normally and writes its result to `next_pc`. Returns the signal
/// number when the block faulted; the caller can then fall back to the
/// interpreter instead of letting the process die.
int ivm_jit_guard_call(ivm_jit_function fn,
                       uint32_t *state,
                       uint32_t ram_size,
                       void *ram,
                       uint32_t *next_pc);

#ifdef __cplusplus
}
#endif

#endif
