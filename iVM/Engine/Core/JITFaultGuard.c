#include "JITFaultGuard.h"

#include <fcntl.h>
#include <setjmp.h>
#include <signal.h>
#include <stddef.h>
#include <string.h>
#include <unistd.h>

/// Generated ARM64 runs on a machine's worker thread. While a block runs that
/// thread is "armed": a fault longjmps back to the guard instead of closing
/// the app. Faults on any other thread are written to the engine log and then
/// handed to the previous handler or the default action, so iVM still dies
/// like an app that crashed, but leaves a line behind that says why.
///
/// The handler uses only async-signal-safe calls: write(), signal math and
/// plain memory. No malloc, no locks, no stdio.

static __thread sigjmp_buf ivm_jit_env;
static __thread volatile sig_atomic_t ivm_jit_armed = 0;

static int ivm_log_fd = -1;
static int ivm_installed = 0;

static struct sigaction ivm_old_segv;
static struct sigaction ivm_old_bus;
static struct sigaction ivm_old_ill;
static struct sigaction ivm_old_trap;
static struct sigaction ivm_old_abrt;
static struct sigaction ivm_old_fpe;

static size_t ivm_append(char *dst, size_t cap, size_t pos, const char *text) {
    while (*text != '\0' && pos + 1 < cap) {
        dst[pos++] = *text++;
    }
    return pos;
}

static size_t ivm_append_number(char *dst, size_t cap, size_t pos, unsigned long long value) {
    char digits[24];
    int count = 0;
    if (value == 0) {
        digits[count++] = '0';
    }
    while (value > 0 && count < (int)sizeof(digits)) {
        digits[count++] = (char)('0' + (value % 10));
        value /= 10;
    }
    while (count > 0 && pos + 1 < cap) {
        dst[pos++] = digits[--count];
    }
    return pos;
}

static size_t ivm_append_hex(char *dst, size_t cap, size_t pos, uintptr_t value) {
    static const char hex[] = "0123456789ABCDEF";
    pos = ivm_append(dst, cap, pos, "0x");
    int started = 0;
    for (int shift = (int)(sizeof(uintptr_t) * 8) - 4; shift >= 0; shift -= 4) {
        unsigned digit = (unsigned)((value >> shift) & 0xF);
        if (digit != 0 || started || shift == 0) {
            started = 1;
            if (pos + 1 < cap) dst[pos++] = hex[digit];
        }
    }
    return pos;
}

static void ivm_write_all(const char *bytes, size_t length) {
    int fd = ivm_log_fd;
    if (fd < 0) return;
    size_t done = 0;
    while (done < length) {
        ssize_t written = write(fd, bytes + done, length - done);
        if (written <= 0) break;
        done += (size_t)written;
    }
}

static void ivm_write_signal_line(const char *tag, int sig, uintptr_t address) {
    char line[128];
    size_t pos = 0;
    pos = ivm_append(line, sizeof(line), pos, tag);
    pos = ivm_append(line, sizeof(line), pos, "signal ");
    pos = ivm_append_number(line, sizeof(line), pos, (unsigned long long)sig);
    pos = ivm_append(line, sizeof(line), pos, " at ");
    pos = ivm_append_hex(line, sizeof(line), pos, address);
    pos = ivm_append(line, sizeof(line), pos, "\n");
    ivm_write_all(line, pos);
}

static struct sigaction *ivm_old_action(int sig) {
    switch (sig) {
    case SIGSEGV: return &ivm_old_segv;
    case SIGBUS: return &ivm_old_bus;
    case SIGILL: return &ivm_old_ill;
    case SIGTRAP: return &ivm_old_trap;
    case SIGABRT: return &ivm_old_abrt;
    case SIGFPE: return &ivm_old_fpe;
    default: return NULL;
    }
}

static void ivm_signal_handler(int sig, siginfo_t *info, void *context) {
    (void)context;
    uintptr_t address = 0;
    if (info != NULL &&
        (sig == SIGSEGV || sig == SIGBUS || sig == SIGILL || sig == SIGTRAP || sig == SIGFPE)) {
        address = (uintptr_t)info->si_addr;
    }

    // Only the three signals generated ARM64 can raise count as a JIT fault.
    // A process-directed SIGABRT or a debugger's SIGTRAP must never be
    // swallowed as a translator fallback while a block happens to be armed.
    int fromGeneratedCode = sig == SIGSEGV || sig == SIGBUS || sig == SIGILL;
    if (ivm_jit_armed && fromGeneratedCode) {
        ivm_jit_armed = 0;
        ivm_write_signal_line("[jit-fault] ", sig, address);
        siglongjmp(ivm_jit_env, sig);
        // siglongjmp does not return.
    }

    ivm_write_signal_line("[crash] ", sig, address);

    // Put the previous action back and let the fault happen again, so logging
    // never swallows a crash or a debugger's breakpoint.
    struct sigaction *old = ivm_old_action(sig);
    if (old != NULL) {
        sigaction(sig, old, NULL);
    } else {
        signal(sig, SIG_DFL);
    }
}

int ivm_jit_guard_install(const char *log_path) {
    if (ivm_installed) return 1;

    if (log_path != NULL && ivm_log_fd < 0) {
        ivm_log_fd = open(log_path, O_WRONLY | O_APPEND | O_CREAT, 0644);
    }

    struct sigaction action;
    memset(&action, 0, sizeof(action));
    action.sa_sigaction = ivm_signal_handler;
    action.sa_flags = SA_SIGINFO;
    sigemptyset(&action.sa_mask);

    int ok = 0;
    if (sigaction(SIGSEGV, &action, &ivm_old_segv) == 0) ok = 1;
    sigaction(SIGBUS, &action, &ivm_old_bus);
    sigaction(SIGILL, &action, &ivm_old_ill);
    sigaction(SIGTRAP, &action, &ivm_old_trap);
    sigaction(SIGABRT, &action, &ivm_old_abrt);
    sigaction(SIGFPE, &action, &ivm_old_fpe);

    if (ok) ivm_installed = 1;
    return ok;
}

void ivm_jit_guard_log(const char *message) {
    if (message == NULL) return;
    size_t length = 0;
    while (message[length] != '\0') length++;
    ivm_write_all(message, length);
}

int ivm_jit_guard_call(ivm_jit_function fn,
                       uint32_t *state,
                       uint32_t ram_size,
                       void *ram,
                       uint32_t *next_pc) {
    if (!ivm_installed) {
        *next_pc = fn(state, ram_size, ram);
        return 0;
    }

    ivm_jit_armed = 1;
    int sig = sigsetjmp(ivm_jit_env, 1);
    if (sig == 0) {
        *next_pc = fn(state, ram_size, ram);
        ivm_jit_armed = 0;
        return 0;
    }

    // The handler ran on this thread. Explicitly unblock the signal in case
    // this libc's sigsetjmp did not save the signal mask.
    ivm_jit_armed = 0;
    sigset_t unblock;
    sigemptyset(&unblock);
    sigaddset(&unblock, sig);
    sigprocmask(SIG_UNBLOCK, &unblock, NULL);
    return sig;
}
