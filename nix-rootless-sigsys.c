/*
 * nix-rootless-sigsys: freestanding SIGSYS shim for glibc binaries on
 * Android. Android's seccomp policy traps several syscalls that glibc 2.40
 * issues during startup and normal operation. The glibc startup sites for
 * set_robust_list and rseq are patched at build time; this shim covers the
 * remaining trapped syscalls by returning -ENOSYS so glibc falls back to
 * older code paths.
 *
 * The handler only sets uc_mcontext.regs[0] (offset 184 in the ucontext)
 * to -ENOSYS and returns. Android delivers SIGSYS with pc already past the
 * svc instruction, so the handler must NOT advance pc.
 */
#if defined(__aarch64__)
typedef unsigned long u64;

struct k_sigaction {
    void (*handler)(int, void *, void *);
    unsigned long flags;
    void (*restorer)(void);
    unsigned long mask;
};

static void nix3a_sigsys_handler(int sig, void *info, void *ctx)
{
    /* ucontext_t.uc_mcontext.regs[0] == x0, at byte offset 184. */
    *(long *)((char *)ctx + 184) = -38; /* -ENOSYS */
}

__attribute__((constructor))
static void nix3a_sigsys_init(void)
{
    struct k_sigaction sa;
    sa.handler = nix3a_sigsys_handler;
    sa.flags = 4; /* SA_SIGINFO */
    sa.restorer = 0;
    sa.mask = 0;

    register long x0 __asm__("x0") = 31; /* SIGSYS */
    register long x1 __asm__("x1") = (long)&sa;
    register long x2 __asm__("x2") = 0;  /* oldact */
    register long x3 __asm__("x3") = 8;  /* sigsetsize */
    register long x8 __asm__("x8") = 134; /* rt_sigaction */
    __asm__ volatile("svc #0"
                     : "+r"(x0)
                     : "r"(x1), "r"(x2), "r"(x3), "r"(x8)
                     : "memory");
}
#else
/* Non-aarch64 hosts (build/test only): empty shim. */
int nix3a_sigsys_dummy(void) { return 0; }
#endif
