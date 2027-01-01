/*
 * tllvm - TLL Native Launcher
 *
 * Usage: tllvm <file.tllbc>
 *
 * This is the Bootstrap/Host layer. It:
 *   1. Loads a .tllbc (JSON bytecode) file
 *   2. Creates a minimal VM to execute the bytecode
 *   3. Provides Host ABI (io, fs, etc.)
 *
 * It does NOT implement TLL language semantics.
 * The TLL VM (runtime/vm.tll) is the source of truth for language semantics.
 *
 * Architecture:
 *   tllvm (this) -> vm_run.tllbc -> TLL VM (vm.tll) -> user program
 *
 * Exit contract (P0-2):
 *   Every termination path returns through the single `finish` label below, so
 *   stdout is flushed exactly once and the exit code is observable. vm.c no
 *   longer calls exit() on any error path.
 */
#include "tllvm.h"
#include <time.h>
#include <stdlib.h>
#ifdef _WIN32
#include <windows.h>
#endif

/* Scheduler trace dump (defined in vm.c) */
extern void sched_trace_dump(void);

/* Process API globals (P0-2.2) */
int tll_argc = 0;
char **tll_argv = NULL;
int tll_exit_code = 0;
int tll_should_exit = 0;

/* ---- 失败取证（P0-3）------------------------------------------------------
 * g_phase 只记录当前阶段，不打印、无 IO 开销；只在崩溃或显式要求时写 stderr。
 * TLL_TRACE_EXIT=1 时正常退出也打一行 phase + code，便于脚本与门禁归因。
 * 未处理异常（访问违例、栈溢出等）经 tll_crash_filter 打出异常码与地址。
 * -------------------------------------------------------------------------- */
static const char *volatile g_phase = "boot";
static volatile int g_trace_exit = 0;

static void set_phase(const char *p) { g_phase = p; }

#ifdef _WIN32
static LONG WINAPI tll_crash_filter(EXCEPTION_POINTERS *ep) {
    fprintf(stderr, "tllvm: unhandled exception phase=%s code=0x%08lX addr=%p\n",
            (const char *)g_phase,
            (unsigned long)ep->ExceptionRecord->ExceptionCode,
            ep->ExceptionRecord->ExceptionAddress);
    fflush(stderr);
    fflush(stdout);
    return EXCEPTION_EXECUTE_HANDLER;
}
#endif

int main(int argc, char *argv[]) {
    int rc = 0;
    TLLProgram *prog = NULL;
    TLLVM *vm = NULL;

#ifdef _WIN32
    SetUnhandledExceptionFilter(tll_crash_filter);
#endif
    g_trace_exit = (getenv("TLL_TRACE_EXIT") != NULL) ? 1 : 0;

    /* TOOL-004：调试器开关与断点是启动参数，不能污染 process.argv ——
     * 程序看到的 argv[1] 必须是容器路径、argv[2] 起才是用户参数（bench 与 examples 都依赖这个位置）。
     * 所以先把标志剥掉，再按原顺序重建一份 argv 交给进程内 API。 */
    {
        static char *fwd[4096];
        int fwdCount = 0;
        int ai;
        for (ai = 0; ai < argc; ai++) {
            if (strcmp(argv[ai], "--debug") == 0) {
                tll_debug_enable(1);
                tll_debug_stop_at_entry();
                continue;
            }
            if (strcmp(argv[ai], "--break") == 0 || strncmp(argv[ai], "--break=", 8) == 0) {
                const char *spec = (argv[ai][7] == '=') ? (argv[ai] + 8)
                                                       : ((ai + 1 < argc) ? argv[++ai] : NULL);
                if (!spec || tll_debug_add_breakpoint(spec) != 0) {
                    fprintf(stderr, "tllvm: bad breakpoint '%s'; use --break <file>:<line> or --break <line>\n",
                            spec ? spec : "");
                    rc = 2;
                    set_phase("bad-breakpoint");
                    goto finish;
                }
                tll_debug_enable(1);
                continue;
            }
            if (fwdCount >= 4096) {
                fprintf(stderr, "tllvm: too many arguments\n");
                rc = 2;
                set_phase("argv-overflow");
                goto finish;
            }
            fwd[fwdCount++] = argv[ai];
        }
        if (fwdCount < 2) {
            fprintf(stderr, "Usage: tllvm [--debug] [--break <file>:<line>|--break <line>] <file.tllbc> [args...]\n");
            fprintf(stderr, "TLL Native Launcher v1.1.0 - Bootstrap/Host layer only\n");
            fprintf(stderr, "  --debug            stop at the first instruction and read commands from stdin\n");
            fprintf(stderr, "  --break <spec>     stop before the instruction mapped to that source line\n");
            rc = 1;
            set_phase("usage");
            goto finish;
        }
        tll_argc = fwdCount;
        tll_argv = fwd;
    }

    set_phase("load");
    prog = tll_load_program(tll_argv[1]);
    if (!prog) {
        fprintf(stderr, "tllvm: failed to load %s\n", tll_argv[1]);
        rc = 1;
        goto finish;
    }

    set_phase("vm-create");
    vm = tll_vm_create(prog);

    /* Seed random number generator (TLL-017: xorshift seeded from CSPRNG in vm.c) */
    srand((unsigned int)time(NULL));
    /* TLL-013: allow disabling hard-exit on uncaught exception for long-running processes */
    if (getenv("TLL_NO_EXIT_ON_UNCAUGHT")) tll_exit_on_uncaught = 0;

    set_phase("run");
    tll_vm_run(vm);

    /* Dump scheduler trace if enabled */
    set_phase("trace-dump");
    sched_trace_dump();

    set_phase("vm-free");
    tll_vm_free(vm);
    /* TLL-027: free program and its resources */
    if (prog) {
        for (int fi = 0; fi < prog->functionCount; fi++) {
            if (prog->functions[fi].name) free(prog->functions[fi].name);
            if (prog->functions[fi].instructions) free(prog->functions[fi].instructions);
        }
        if (prog->functions) free(prog->functions);
        if (prog->constants) free(prog->constants);
        free(prog);
    }
    rc = tll_exit_code;
    set_phase("done");

finish:
    fflush(stdout);
    if (g_trace_exit) {
        fprintf(stderr, "tllvm: exit phase=%s code=%d\n", (const char *)g_phase, rc);
        fflush(stderr);
    }
    return rc;
}
