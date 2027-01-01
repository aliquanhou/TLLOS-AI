/*
 * debugger.c — TLL 最小命令行调试器（TOOL-004）
 *
 * 台账判据：能在一个 .tll 上断点，异常时打印完整 TLL 栈帧。
 *
 * 为什么放在宿主而不是 TLL 层：断点要拦的是"下一条指令执行之前"这个时刻，
 * 只有解释循环自己知道那是哪一条（vm.c 的 tll_vm_exec），TLL 层拿不到控制权。
 * 源码位置来自容器里的 v2 源码映射（TLLFunction.mapPc/mapLine/mapCol + program.sources），
 * 由 tll_position_of 解析，和错误对象里已有 stack 字段用的是同一套坐标。
 *
 * 边界（写进 docs/study/evidence/debug-tool004.txt）：
 *   - 只认源码映射里有的位置；容器不带 maps 时无法下断点，会在 --break 时直接拒绝。
 *   - 命令集是 c/s/n/bt/b/info/q，没有变量求值（寄存器与局部变量在解释器里没有稳定的
 *     名字可达，硬做会给出误导性结果）。
 *   - 断点/单步只在装了调试器的那一次运行生效；不带 --debug 时解释循环连 tick 都不进。
 */
#include "tllvm.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>
#ifdef _WIN32
#define dbg_stricmp _stricmp
#else
#include <strings.h>
#define dbg_stricmp strcasecmp
#endif

#define TLL_DBG_MAX_BREAK  32
#define TLL_DBG_MAX_TRACE  64
#define TLL_DBG_LINE_MAX   512

typedef struct {
    char *file;   /* NULL = 任意文件，只按行号匹配 */
    int line;
} TllDbgBreak;

typedef struct {
    const char *fn;    /* 指向 program 内的稳定字符串，不复制 */
    const char *file;
    int line;
    int col;
    int pc;
} TllDbgFrame;

static TllDbgBreak g_breaks[TLL_DBG_MAX_BREAK];
static int g_breakCount = 0;

static int g_enabled = 0;
static int g_aborted = 0;

/* 恢复模式：0 = 一路跑到下一个断点；1 = 下一条指令就停；2 = 下一"行"就停 */
static int g_mode = 0;
static TLLFunction *g_anchorFn = NULL;
static int g_anchorLine = 0;

/* 刚停过的那一行（同一帧），用来避免同一行上被若干条指令连续触发。 */
static TLLFunction *g_suppressFn = NULL;
static int g_suppressLine = 0;



static TllDbgFrame g_throwFrames[TLL_DBG_MAX_TRACE];
static int g_throwDepth = 0;

/* 和 vm.c 里的 stack_function_label 保持同一套显示规则：__main__ 显示成 main，
 * 链接器生成的 __mod_xxx__fn 去掉模块前缀。两处若不一致，回溯里的函数名会对不上。 */
static const char *dbg_fn_label(const char *name) {
    if (!name) return "<anonymous>";
    if (strcmp(name, "__main__") == 0) return "main";
    if (strncmp(name, "__mod_", 6) == 0) {
        const char *sep = strstr(name + 6, "__");
        if (sep) return sep + 2;
    }
    return name;
}

int tll_debug_enabled(void) { return g_enabled; }

/* 显式 --debug 启动时先在第 0 条指令上停一次：调试器总要让人看见自己起来了。 */
void tll_debug_stop_at_entry(void) { g_mode = 1; }

void tll_debug_enable(int on) {
    g_enabled = on ? 1 : 0;
    if (!g_enabled) { g_mode = 0; g_aborted = 0; }
}

/* 断点规格：<file>:<line> 或只写 <line>（任意文件）。Windows 路径里带盘符冒号，
 * 所以从右往左找最后一个冒号后面的数字段，而不是简单 split。 */
int tll_debug_add_breakpoint(const char *spec) {
    if (!spec || !spec[0]) return -1;
    if (g_breakCount >= TLL_DBG_MAX_BREAK) return -1;

    const char *colon = strrchr(spec, ':');
    const char *num = colon ? colon + 1 : spec;
    char *end = NULL;
    long line = strtol(num, &end, 10);
    if (!end || end == num || *end != '\0' || line <= 0) return -1;

    char *file = NULL;
    if (colon) {
        size_t n = (size_t)(colon - spec);
        if (n == 0) return -1;
        file = (char *)malloc(n + 1);
        if (!file) return -1;
        memcpy(file, spec, n);
        file[n] = '\0';
    }
    g_breaks[g_breakCount].file = file;
    g_breaks[g_breakCount].line = (int)line;
    g_breakCount++;
    return 0;
}

/* 文件比较只认"文件名"这一层：容器里记的是编译时给的输入名，用户下断点时给的
 * 往往是绝对路径（或反过来）。前缀对不上就把断点静默放空，而那种失败看不出来，
 * 所以按 basename 比，Windows 上不分大小写。 */
static const char *dbg_basename(const char *p) {
    const char *cut;
    const char *q;
    if (!p) return NULL;
    cut = p;
    for (q = p; *q; q++) {
        if (*q == '/' || *q == '\\') cut = q + 1;
    }
    return cut;
}

static int dbg_file_matches(const char *spec, const char *actual) {
    const char *a;
    const char *b;
    if (!spec) return 1;
    if (!actual) return 0;
    a = dbg_basename(spec);
    b = dbg_basename(actual);
    if (!a || !b || !a[0] || !b[0]) return 0;
    return dbg_stricmp(a, b) == 0;
}

static int dbg_position(TLLVM *vm, TLLFrame *frame, const char **file, int *line, int *col) {
    if (!vm || !vm->program || !frame || !frame->function) return 0;
    return tll_position_of(vm->program, frame->function, frame->pc, file, line, col);
}

static void dbg_print_location(TLLFrame *frame, const char *file, int line, int col, int pc, FILE *out) {
    if (file && file[0]) {
        fprintf(out, " (%s:%d:%d, pc %d)", file, line, col, pc);
    } else {
        fprintf(out, " (pc %d)", pc);
    }
}

static void dbg_print_frame(int index, TLLFrame *f, TLLProgram *prog, FILE *out) {
    const char *file = NULL;
    int line = 0, col = 0;
    int pc = f && f->pc > 0 ? f->pc - 1 : 0;
    if (f && f->function && prog) tll_position_of(prog, f->function, pc, &file, &line, &col);
    fprintf(out, "  #%d  %s", index, f && f->function ? dbg_fn_label(f->function->name) : "<anonymous>");
    dbg_print_location(f, file, line, col, pc, out);
    fprintf(out, "\n");
}

void tll_debug_print_stack(TLLVM *vm, FILE *out) {
    if (!vm || vm->callStackSize <= 0) {
        fprintf(out, "  <no TLL frames>\n");
        return;
    }
    int i;
    for (i = vm->callStackSize - 1; i >= 0; i--) {
        dbg_print_frame(vm->callStackSize - 1 - i, vm->callStack[i], vm->program, out);
    }
}

/* 抛点快照：throw_exception 一进来就记，因为再往下就是逐层出栈，
 * 等决定"没人接"的时候栈已经没了。后抛的覆盖先抛的——最后那次才是逃出去的那个。 */
void tll_debug_record_throw(TLLVM *vm) {
    g_throwDepth = 0;
    if (!vm || vm->callStackSize <= 0) return;
    int i;
    for (i = vm->callStackSize - 1; i >= 0 && g_throwDepth < TLL_DBG_MAX_TRACE; i--) {
        TLLFrame *f = vm->callStack[i];
        if (!f || !f->function) continue;
        TllDbgFrame *slot = &g_throwFrames[g_throwDepth++];
        slot->fn = f->function->name;
        slot->pc = f->pc > 0 ? f->pc - 1 : 0;
        slot->file = NULL;
        slot->line = 0;
        slot->col = 0;
        if (vm->program) {
            tll_position_of(vm->program, f->function, slot->pc, &slot->file, &slot->line, &slot->col);
        }
    }
}

void tll_debug_print_last_throw(FILE *out) {
    if (g_throwDepth <= 0) return;
    fprintf(out, "TLL stack (innermost first):\n");
    int i;
    for (i = 0; i < g_throwDepth; i++) {
        TllDbgFrame *f = &g_throwFrames[i];
        fprintf(out, "  at %s", dbg_fn_label(f->fn));
        if (f->file && f->file[0]) {
            fprintf(out, " (%s:%d:%d, pc %d)", f->file, f->line, f->col, f->pc);
        } else {
            fprintf(out, " (pc %d)", f->pc);
        }
        fprintf(out, "\n");
    }
    fprintf(out, "  (%d frame%s)\n", g_throwDepth, g_throwDepth == 1 ? "" : "s");
}

static int dbg_breakpoint_hit(const char *file, int line) {
    int i;
    for (i = 0; i < g_breakCount; i++) {
        if (g_breaks[i].line != line) continue;
        if (!dbg_file_matches(g_breaks[i].file, file)) continue;
        return 1;
    }
    return 0;
}

static void dbg_list_breakpoints(FILE *out) {
    if (g_breakCount == 0) { fprintf(out, "  (no breakpoints)\n"); return; }
    int i;
    for (i = 0; i < g_breakCount; i++) {
        fprintf(out, "  #%d  %s:%d\n", i + 1,
                g_breaks[i].file ? g_breaks[i].file : "*", g_breaks[i].line);
    }
}

static char *dbg_trim(char *s) {
    while (*s && isspace((unsigned char)*s)) s++;
    char *end = s + strlen(s);
    while (end > s && isspace((unsigned char)end[-1])) end--;
    *end = '\0';
    return s;
}

/* 停住之后进命令循环，直到某条命令要求继续/单步/退出。
 * EOF 按退出处理：管道喂命令时若命令不够，绝不能当作"继续"——那会静默跑完整个程序，
 * 让门禁以为断点没生效。 */
static void dbg_prompt(TLLVM *vm, TLLFrame *frame, const char *file, int line, int col, int pc) {
    char buf[TLL_DBG_LINE_MAX];
    fprintf(stderr, "* stop");
    dbg_print_location(frame, file, line, col, pc, stderr);
    fprintf(stderr, " in %s\n", frame && frame->function ? dbg_fn_label(frame->function->name) : "<anonymous>");

    for (;;) {
        fprintf(stderr, "(tll-dbg) ");
        fflush(stderr);
        fflush(stdout);
        if (!fgets(buf, sizeof(buf), stdin)) {
            fprintf(stderr, "\ndebugger: stdin closed, aborting the run\n");
            g_aborted = 1;
            tll_should_exit = 1;
            tll_exit_code = 3;
            return;
        }
        char *cmd = dbg_trim(buf);
        if (!cmd[0]) continue;

        if (!strcmp(cmd, "c") || !strcmp(cmd, "cont") || !strcmp(cmd, "continue")) {
            g_mode = 0;
            return;
        }
        if (!strcmp(cmd, "s") || !strcmp(cmd, "step")) {
            g_mode = 1;
            return;
        }
        if (!strcmp(cmd, "n") || !strcmp(cmd, "next")) {
            g_mode = 2;
            g_anchorFn = frame ? frame->function : NULL;
            g_anchorLine = line;
            return;
        }
        if (!strcmp(cmd, "bt") || !strcmp(cmd, "backtrace")) {
            tll_debug_print_stack(vm, stderr);
            continue;
        }
        if (!strcmp(cmd, "info") || !strcmp(cmd, "breakpoints")) {
            dbg_list_breakpoints(stderr);
            continue;
        }
        if (!strcmp(cmd, "q") || !strcmp(cmd, "quit") || !strcmp(cmd, "abort")) {
            fprintf(stderr, "debugger: aborted by user\n");
            g_aborted = 1;
            tll_should_exit = 1;
            tll_exit_code = 3;
            return;
        }
        if (!strcmp(cmd, "help") || !strcmp(cmd, "?")) {
            fprintf(stderr,
                    "  c/continue   resume until the next breakpoint\n"
                    "  s/step       run one bytecode instruction\n"
                    "  n/next       run until the source line changes\n"
                    "  bt           print the TLL call stack\n"
                    "  b <spec>     add a breakpoint (<file>:<line> or <line>)\n"
                    "  info         list breakpoints\n"
                    "  q            abort the run (exit code 3)\n");
            continue;
        }
        if (cmd[0] == 'b' && (cmd[1] == ' ' || cmd[1] == '\t')) {
            if (tll_debug_add_breakpoint(dbg_trim(cmd + 1)) == 0) {
                fprintf(stderr, "  added\n");
                dbg_list_breakpoints(stderr);
            } else {
                fprintf(stderr, "  bad breakpoint spec; use <file>:<line> or <line>\n");
            }
            continue;
        }
        fprintf(stderr, "  unknown command '%s' (type help)\n", cmd);
    }
}

/* 每条指令执行前调用。停不停由三个来源决定：单步模式、行步模式、断点表。 */
void tll_debug_tick(TLLVM *vm, TLLFrame *frame) {
    if (!g_enabled || g_aborted) return;
    if (!frame || !frame->function) return;

    const char *file = NULL;
    int line = 0, col = 0;
    int pc = frame->pc;
    int havePos = dbg_position(vm, frame, &file, &line, &col);

    /* 一行常常编译成好几条指令。断点是"行"级的，若不抑制，continue 之后会在同一行
     * 的第二条指令上再停一次，看着像 continue 没生效。一旦离开这一行（或换帧）就解除抑制，
     * 所以循环体每轮回来仍然会停。 */
    if (g_suppressFn && (frame->function != g_suppressFn || !havePos || line != g_suppressLine)) {
        g_suppressFn = NULL;
        g_suppressLine = 0;
    }

    int stop = 0;
    if (g_mode == 1) {
        stop = 1;
        g_mode = 0;
    } else if (g_mode == 2) {
        if (frame->function != g_anchorFn || !havePos || line != g_anchorLine) {
            stop = 1;
            g_mode = 0;
        }
    } else if (havePos && dbg_breakpoint_hit(file, line) &&
               !(frame->function == g_suppressFn && line == g_suppressLine)) {
        stop = 1;
    }
    if (!stop) return;

    g_suppressFn = frame->function;
    g_suppressLine = line;
    dbg_prompt(vm, frame, file, line, col, pc);
}
