/*
 * seedc - TLL OS genesis seed compiler, written in C99, no dependencies.
 *
 * This is the FIRST ignition of the TLL toolchain: a compiler whose entire
 * behaviour can be read in one file. It emits the same JSON bytecode the
 * native launcher (host/c/tllvm) already executes, so the seed needs no VM of
 * its own and no opaque artifact anywhere in the chain:
 *
 *     seedc.c (auditable) -> foo.tllbc -> tllvm  -> stdout / exit code
 *
 * Language accepted: TLL-1, the deliberately small bootstrap subset described
 * in genesis/LADDER.md. Anything outside TLL-1 is a hard error with a line
 * number - the seed never guesses.
 *
 * TLL-1 adds modules on top of TLL-0: `from "./x.tll" import a, b`. The rules
 * are written down in docs/MODULES.md (D-M1..D-M8, spec clauses R-80..R-87) and
 * the seed implements exactly those, no more. Still one file, still no VM of its
 * own.
 *
 * Usage: seedc <input.tll> -o <output.tllbc>
 */

#include <ctype.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* ------------------------------------------------------------------ errors */

static const char *g_file = "";
static int g_line = 0;

static void die(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    fprintf(stderr, "seedc: %s:%d: error: ", g_file, g_line);
    vfprintf(stderr, fmt, ap);
    fputc('\n', stderr);
    va_end(ap);
    exit(1);
}

static void *xmalloc(size_t n) {
    void *p = malloc(n ? n : 1);
    if (!p) { fprintf(stderr, "seedc: out of memory\n"); exit(2); }
    return p;
}

static void *xrealloc(void *p, size_t n) {
    void *q = realloc(p, n ? n : 1);
    if (!q) { fprintf(stderr, "seedc: out of memory\n"); exit(2); }
    return q;
}

static char *xstrdup(const char *s) {
    size_t n = strlen(s) + 1;
    char *p = (char *)xmalloc(n);
    memcpy(p, s, n);
    return p;
}

/* --------------------------------------------------------------- tokenizer */

enum { T_EOF = 0, T_ID, T_INT, T_STR, T_PUNCT };

typedef struct {
    int kind;
    char *text;   /* identifier, punctuator, or decoded string literal */
    long ival;    /* T_INT */
    int line;
} Tok;

static Tok *g_tok = NULL;
static int  g_ntok = 0, g_tokcap = 0, g_pos = 0;

static void tok_push(int kind, const char *text, long ival, int line) {
    if (g_ntok == g_tokcap) {
        g_tokcap = g_tokcap ? g_tokcap * 2 : 256;
        g_tok = (Tok *)xrealloc(g_tok, (size_t)g_tokcap * sizeof(Tok));
    }
    g_tok[g_ntok].kind = kind;
    g_tok[g_ntok].text = text ? xstrdup(text) : NULL;
    g_tok[g_ntok].ival = ival;
    g_tok[g_ntok].line = line;
    g_ntok++;
}

static void tokenize(const char *src) {
    int line = 1;
    const char *p = src;
    g_ntok = 0;          /* every module tokenises into its own stream */
    g_pos = 0;
    while (*p) {
        if (*p == '\n') { line++; p++; continue; }
        if (isspace((unsigned char)*p)) { p++; continue; }
        /* comments: line comments and block comments; block comments do not nest */
        if (p[0] == '/' && p[1] == '/') {
            while (*p && *p != '\n') p++;
            continue;
        }
        if (p[0] == '/' && p[1] == '*') {
            p += 2;
            while (*p && !(p[0] == '*' && p[1] == '/')) { if (*p == '\n') line++; p++; }
            if (!*p) die("unterminated block comment");
            p += 2;
            continue;
        }
        if (isalpha((unsigned char)*p) || *p == '_') {
            const char *s = p;
            while (isalnum((unsigned char)*p) || *p == '_') p++;
            char *id = (char *)xmalloc((size_t)(p - s) + 1);
            memcpy(id, s, (size_t)(p - s));
            id[p - s] = 0;
            tok_push(T_ID, id, 0, line);
            free(id);
            continue;
        }
        if (isdigit((unsigned char)*p)) {
            const char *s = p;
            while (isdigit((unsigned char)*p)) p++;
            if (*p == '.') die("float literals are outside TLL-1");
            char *num = (char *)xmalloc((size_t)(p - s) + 1);
            memcpy(num, s, (size_t)(p - s));
            num[p - s] = 0;
            tok_push(T_INT, NULL, strtol(num, NULL, 10), line);
            free(num);
            continue;
        }
        if (*p == '"') {
            p++;
            char *buf = (char *)xmalloc(strlen(p) + 1);
            size_t n = 0;
            while (*p && *p != '"') {
                if (*p == '\\') {
                    p++;
                    switch (*p) {
                        case 'n': buf[n++] = '\n'; break;
                        case 't': buf[n++] = '\t'; break;
                        case 'r': buf[n++] = '\r'; break;
                        case '"': buf[n++] = '"';  break;
                        case '\\': buf[n++] = '\\'; break;
                        case '0': buf[n++] = '\0'; break;
                        default: die("unknown escape \\%c", *p);
                    }
                    p++;
                } else {
                    if (*p == '\n') line++;
                    buf[n++] = *p++;
                }
            }
            if (*p != '"') die("unterminated string literal");
            p++;
            buf[n] = 0;
            tok_push(T_STR, buf, 0, line);
            free(buf);
            continue;
        }
        /* two-character punctuators we actually use */
        if ((p[0] == '=' && p[1] == '=') || (p[0] == '!' && p[1] == '=') ||
            (p[0] == '<' && p[1] == '=') || (p[0] == '>' && p[1] == '=') ||
            (p[0] == '&' && p[1] == '&') || (p[0] == '|' && p[1] == '|') ||
            (p[0] == '-' && p[1] == '>')) {
            char two[3] = { p[0], p[1], 0 };
            tok_push(T_PUNCT, two, 0, line);
            p += 2;
            continue;
        }
        {
            char one[2] = { *p, 0 };
            if (strchr("+-*/%(){}<>=!.,:;[]", *p)) {
                tok_push(T_PUNCT, one, 0, line);
                p++;
                continue;
            }
        }
        die("unexpected character '%c' (0x%02X)", *p, (unsigned char)*p);
    }
    tok_push(T_EOF, NULL, 0, line);
}

/* ----------------------------------------------------------------- modules
   Four rules, all of them written down in docs/MODULES.md before this code:

   D-M1/R-80  the entry file is module 0; dependencies take 1..N in the order a
              depth-first walk first reaches them. Numbering is preorder, which
              is what makes "descending index" a valid initialisation order.
   D-M2/R-81  a module's identity is its normalised path: separators unified,
              ./ and ../ resolved textually, .tll appended, key case-folded
              (Windows paths are not case sensitive). Two spellings of the same
              file are ONE module, compiled once and initialised once.
   D-M4/R-85  globalCount stays one program-wide table; each module owns a
              contiguous segment in module order, in declaration order.
   D-M5/R-86  top-level `let` initialisers run dependencies-first: descending
              module index, then the entry module last, all before CALL main.

   Dependency functions are renamed __mod_<n>__<name>. The entry module keeps
   bare names, so the entry thunk stays __mod_0__main exactly as LADDER.md §1
   describes and the VM needs no change. */

typedef struct { char *name; int fnIdx; } FnSym;            /* source name -> function */
typedef struct { char *name; int kind; int idx; } Bind;      /* imported name, 0=fn 1=global */
typedef struct { char *path; char **names; int nnames; int target; int line; } Imp;

typedef struct {
    char *path;          /* normalised path used to open the file              */
    char *key;           /* case-folded path: the module identity              */
    char *src;
    Tok  *tok;
    int   ntok;
    int   tokcap;        /* token capacity travels with the stream: one shared
                            capacity for several streams corrupts the heap */
    int   idx;
    int   state;         /* 0 fresh, 1 on the dfs stack, 2 finished            */
    int   initIdx;       /* the __mod_<n>__init thunk that runs its top-level lets */
    char  prefix[32];    /* "__mod_<n>__" for dependencies, "" for the entry   */
    FnSym *fns;  int nfns,  fncap;
    Bind  *binds; int nbinds, bindcap;
    Imp   *imps;  int nimps,  impcap;
} Module;

static Module *g_mod = NULL;
static int g_nmod = 0, g_modcap = 0;
static int g_curmod = 0;

static char *read_file(const char *path);

static int ends_with(const char *s, const char *suf) {
    size_t a = strlen(s), b = strlen(suf);
    return a >= b && strcmp(s + a - b, suf) == 0;
}

static void path_dir(const char *p, char *out, size_t osz) {
    const char *slash = NULL, *q;
    size_t n;
    for (q = p; *q; q++) if (*q == '/' || *q == '\\') slash = q;
    if (!slash) { out[0] = 0; return; }
    n = (size_t)(slash - p);
    if (n >= osz) n = osz - 1;
    memcpy(out, p, n);
    out[n] = 0;
}

static void path_key(const char *path, char *out, size_t osz) {
    size_t i = 0;
    for (; path[i] && i + 1 < osz; i++) out[i] = (char)tolower((unsigned char)path[i]);
    out[i] = 0;
}

/* Textual normalisation, deliberately not a filesystem call: the same source
   tree must number its modules the same way on any host. */
static void path_norm(const char *cur, const char *imp, char *out, size_t osz) {
    char dir[1024], joined[2048], res[2048];
    char seg[256][128];
    int ns = 0;
    size_t rlen = 0;
    const char *p;

    path_dir(cur, dir, sizeof(dir));
    if (dir[0]) snprintf(joined, sizeof(joined), "%s/%s", dir, imp);
    else snprintf(joined, sizeof(joined), "%s", imp);

    p = joined;
    while (*p && ns < 256) {
        const char *s;
        size_t n;
        while (*p == '/' || *p == '\\') p++;
        if (!*p) break;
        s = p;
        while (*p && *p != '/' && *p != '\\') p++;
        n = (size_t)(p - s);
        if (n >= sizeof(seg[0])) n = sizeof(seg[0]) - 1;
        memcpy(seg[ns], s, n);
        seg[ns][n] = 0;
        ns++;
    }

    res[0] = 0;
    for (int i = 0; i < ns; i++) {
        const char *s = seg[i];
        size_t n;
        if (!strcmp(s, ".")) continue;
        if (!strcmp(s, "..")) {
            while (rlen > 0 && res[rlen - 1] != '/') rlen--;
            if (rlen > 0) rlen--;
            res[rlen] = 0;
            continue;
        }
        n = strlen(s);
        if (rlen + n + 2 >= sizeof(res)) die("module path too long");
        if (rlen > 0) res[rlen++] = '/';
        memcpy(res + rlen, s, n);
        rlen += n;
        res[rlen] = 0;
    }
    if (rlen == 0) die("module path resolves to nothing");
    if (!ends_with(res, ".tll")) {
        if (rlen + 5 >= sizeof(res)) die("module path too long");
        memcpy(res + rlen, ".tll", 4);
        rlen += 4;
        res[rlen] = 0;
    }
    snprintf(out, osz, "%s", res);
}

static int file_exists(const char *path) {
    FILE *f = fopen(path, "rb");
    if (!f) return 0;
    fclose(f);
    return 1;
}

static int mod_add(const char *path) {
    char key[2048];
    Module *m;
    path_key(path, key, sizeof(key));
    for (int i = 0; i < g_nmod; i++)
        if (strcmp(g_mod[i].key, key) == 0) return i;
    if (g_nmod == g_modcap) {
        g_modcap = g_modcap ? g_modcap * 2 : 8;
        g_mod = (Module *)xrealloc(g_mod, (size_t)g_modcap * sizeof(Module));
    }
    m = &g_mod[g_nmod];
    memset(m, 0, sizeof(Module));
    m->path = xstrdup(path);
    m->key = xstrdup(key);
    m->idx = g_nmod;
    if (g_nmod > 0) snprintf(m->prefix, sizeof(m->prefix), "__mod_%d__", g_nmod);
    else m->prefix[0] = 0;
    return g_nmod++;
}

/* Swapping the token stream is what lets one parser serve every module: the
   file/line state that errors report moves with it. */
static void mod_enter(Module *m) {
    g_tok = m->tok;
    g_ntok = m->ntok;
    g_tokcap = m->tokcap;
    g_pos = 0;
    g_file = m->path;
    g_curmod = m->idx;
}

static void mod_leave(Module *m) {
    m->tok = g_tok;
    m->ntok = g_ntok;
    m->tokcap = g_tokcap;
}

static void imp_add(Module *m, const char *path, char *const *names, int nnames, int line) {
    Imp *im;
    if (m->nimps == m->impcap) {
        m->impcap = m->impcap ? m->impcap * 2 : 4;
        m->imps = (Imp *)xrealloc(m->imps, (size_t)m->impcap * sizeof(Imp));
    }
    im = &m->imps[m->nimps];
    memset(im, 0, sizeof(Imp));
    im->path = xstrdup(path);
    im->line = line;
    im->nnames = nnames;
    if (nnames > 0) {
        im->names = (char **)xmalloc((size_t)nnames * sizeof(char *));
        for (int i = 0; i < nnames; i++) im->names[i] = xstrdup(names[i]);
    }
    m->nimps++;
}

/* Collect `from "path" import a, b` from a module's tokens. Resolution and
   recursion happen afterwards, because those reallocate g_mod and swap the
   token stream out from under this scan. */
static void collect_imports(Module *m) {
    int depth = 0;
    for (int i = 0; i < m->ntok; i++) {
        Tok *t = &m->tok[i];
        if (t->kind == T_PUNCT) {
            if (!strcmp(t->text, "{")) depth++;
            else if (!strcmp(t->text, "}")) depth--;
            continue;
        }
        if (depth != 0 || t->kind != T_ID) continue;
        g_file = m->path;
        g_line = t->line;
        if (!strcmp(t->text, "import")) {
            die("write 'from \"./file.tll\" import name': a bare 'import' is not part of TLL-1");
        }
        if (strcmp(t->text, "from") != 0) continue;
        {
            int j = i + 1;
            char *names[128];
            int nnames = 0;
            if (j >= m->ntok || m->tok[j].kind != T_STR)
                die("expected a quoted module path after 'from'");
            {
                char *path = m->tok[j].text;
                j++;
                if (j >= m->ntok || m->tok[j].kind != T_ID || strcmp(m->tok[j].text, "import") != 0)
                    die("expected 'import' after the module path '%s'", path);
                j++;
                for (;;) {
                    if (j >= m->ntok || m->tok[j].kind != T_ID)
                        die("expected a name to import from '%s'", path);
                    if (nnames < 128) names[nnames++] = m->tok[j].text;
                    j++;
                    if (j < m->ntok && m->tok[j].kind == T_PUNCT && !strcmp(m->tok[j].text, ",")) { j++; continue; }
                    break;
                }
                imp_add(m, path, names, nnames, t->line);
                i = j - 1;      /* the whole statement is consumed; continue after it */
            }
        }
    }
}

static void mod_load(int mi, int *stack, int depth, const char *fromfile, int line) {
    Module *m = &g_mod[mi];
    char full[2048];
    if (m->state == 2) return;
    if (m->state == 1) {
        fprintf(stderr, "seedc: %s:%d: error: circular import: ", fromfile, line);
        for (int i = 0; i < depth && i < 128; i++) fprintf(stderr, "%s -> ", g_mod[stack[i]].path);
        fprintf(stderr, "%s\n", m->path);
        exit(1);
    }
    if (!m->src) {
        if (!file_exists(m->path)) {
            fprintf(stderr, "seedc: %s:%d: error: cannot resolve module: %s\n", fromfile, line, m->path);
            exit(1);
        }
        m->src = read_file(m->path);
    }
    m->state = 1;
    mod_enter(m);
    tokenize(m->src);
    m->tok = g_tok;                 /* collect_imports reads the saved stream */
    m->ntok = g_ntok;
    m->tokcap = g_tokcap;
    collect_imports(m);
    mod_leave(m);

    if (depth < 128) stack[depth] = mi;
    for (int k = 0; k < g_mod[mi].nimps; k++) {
        int target;
        const char *impath;
        int imline;
        /* g_mod is reallocated by mod_add and by the recursion below, so take
           everything out of the row before touching it again */
        impath = g_mod[mi].imps[k].path;
        imline = g_mod[mi].imps[k].line;
        g_file = g_mod[mi].path;
        g_line = imline;
        path_norm(g_mod[mi].path, impath, full, sizeof(full));
        target = mod_add(full);
        g_mod[mi].imps[k].target = target;
        mod_load(target, stack, depth + 1, g_mod[mi].path, imline);
    }
    g_mod[mi].state = 2;
}

/* --------------------------------------------------------------- constants */

enum { C_INT, C_STR, C_BOOL, C_NULL };

typedef struct {
    int kind;
    long ival;
    char *sval;
} Const;

static Const *g_const = NULL;
static int g_nconst = 0, g_constcap = 0;

static int const_add(int kind, long ival, const char *sval) {
    for (int i = 0; i < g_nconst; i++) {
        if (g_const[i].kind != kind) continue;
        if (kind == C_INT  && g_const[i].ival == ival) return i;
        if (kind == C_BOOL && g_const[i].ival == ival) return i;
        if (kind == C_STR  && strcmp(g_const[i].sval, sval) == 0) return i;
        if (kind == C_NULL) return i;
    }
    if (g_nconst == g_constcap) {
        g_constcap = g_constcap ? g_constcap * 2 : 64;
        g_const = (Const *)xrealloc(g_const, (size_t)g_constcap * sizeof(Const));
    }
    g_const[g_nconst].kind = kind;
    g_const[g_nconst].ival = ival;
    g_const[g_nconst].sval = sval ? xstrdup(sval) : NULL;
    return g_nconst++;
}

/* ---------------------------------------------------------------- opcodes  */
/* Numbers are the values fixed in spec/OPCODES.md; the seed hard-copies them
   so that a change in the spec fails loudly here instead of silently.        */

enum {
    OP_LOAD_CONST = 0, OP_LOAD_VAR = 1, OP_STORE_VAR = 2,
    OP_ADD = 3, OP_SUB = 4, OP_MUL = 5, OP_DIV = 6, OP_MOD = 7,
    OP_EQ = 9, OP_NEQ = 10, OP_LT = 11, OP_GT = 12, OP_LE = 13, OP_GE = 14,
    OP_AND = 15, OP_OR = 16, OP_NOT = 17, OP_NEG = 18,
    OP_JMP = 19, OP_JMP_IF_FALSE = 20, OP_CALL = 21, OP_RET = 22,
    OP_PRINT = 23, OP_PRINTLN = 24, OP_CONCAT = 35, OP_PUSH = 34,
    OP_MAKE_ARRAY = 25, OP_MAKE_MAP = 26, OP_INDEX_GET = 28, OP_INDEX_SET = 29,
    OP_LOAD_BUILTIN = 36,
    OP_LOAD_GLOBAL = 40, OP_STORE_GLOBAL = 41,
    OP_CLOSURE = 42, OP_GET_UPVALUE = 43, OP_SET_UPVALUE = 44, OP_BOX_LOCAL = 45,
    OP_HALT = 32
};

/* ---------------------------------------------------------------- codegen  */

typedef struct {
    int op;
    int ops[32];          /* CLOSURE carries up to 13 env slots after a,b,c */
    int n;
} Instr;

typedef struct {
    char *name;
    int paramCount;
    int localCount;
    int nup;                 /* upvalues inherited from the enclosing function */
    int nbox;                /* boxes allocated for this function's own locals  */
    char *upname[16];
    int   upslot[16];        /* the enclosing function's env slot for that name */
    Instr *code;
    int len, cap;
} Fn;

static Fn   *g_fn = NULL;
static int   g_nfn = 0, g_fncap = 0;
static int   g_cur = -1;        /* function being generated */
static int   g_nextreg = 0;     /* monotonic: no register is never reused      */
static int   g_loopseq = 0;     /* synthesised loop locals must not collide  */

/* --------------------------------------------------------- function scope
   Each function owns a name table. A nested function cannot see the enclosing
   function's locals directly: it sees them as *upvalues*, which the VM stores
   in a per-frame closure environment (a heap box per captured name).

   kind 0 = local:   slot is the frame local slot.
   kind 1 = upvalue: slot is this function's env slot index.
   A captured local keeps its value in a box, so `boxed` means "read and write
   it through GET_UPVALUE/SET_UPVALUE at env, not through the local slot".

   Env slots are laid out as [inherited upvalues 0..nup-1][boxes nup..], so the
   CLOSURE instruction's fixed capture count (nup, frozen when the body starts)
   never collides with a box allocated while the body runs. */
typedef struct { char *name; int slot; int kind; int boxed; int env; } Var;

typedef struct FnCtx {
    struct FnCtx *parent;
    int fnIdx;
    Var *vars; int nvars, varcap;
    int nextreg;
    int nlocs;                   /* local slots handed out; upvalues do NOT use these */
    int cur;
    int started;                 /* body parsing began: the upvalue list is frozen */
    char **caps; int ncaps;      /* names this function must keep in boxes */
} FnCtx;

static FnCtx *g_ctx = NULL;
static Var *g_var = NULL;
static int  g_nvar = 0, g_varcap = 0;

static int fn_new(const char *name, int localCount);   /* defined with the thunks */

static Fn *cur(void) { return &g_fn[g_cur]; }

/* the globals above are the *active* function's table; park/restore them when
   descending into a nested function and coming back. */
static void ctx_park(FnCtx *c) {
    c->vars = g_var; c->nvars = g_nvar; c->varcap = g_varcap;
    c->nextreg = g_nextreg; c->cur = g_cur;
}
static void ctx_restore(FnCtx *c) {
    g_var = c->vars; g_nvar = c->nvars; g_varcap = c->varcap;
    g_nextreg = c->nextreg; g_cur = c->cur;
}

static void fn_push_instr(int op, int a, int b, int c, int n) {
    Fn *f = cur();
    if (f->len == f->cap) {
        f->cap = f->cap ? f->cap * 2 : 64;
        f->code = (Instr *)xrealloc(f->code, (size_t)f->cap * sizeof(Instr));
    }
    f->code[f->len].op = op;
    f->code[f->len].ops[0] = a;
    f->code[f->len].ops[1] = b;
    f->code[f->len].ops[2] = c;
    f->code[f->len].n = n;
    f->len++;
}

static void fn_push_ops(int op, const int *ops, int n) {
    Fn *f = cur();
    if (f->len == f->cap) {
        f->cap = f->cap ? f->cap * 2 : 64;
        f->code = (Instr *)xrealloc(f->code, (size_t)f->cap * sizeof(Instr));
    }
    if (n > 32) die("instruction operand overflow");
    f->code[f->len].op = op;
    for (int i = 0; i < n; i++) f->code[f->len].ops[i] = ops[i];
    f->code[f->len].n = n;
    f->len++;
}

static int  newreg(void) {
    if (g_nextreg >= 4000) die("register pressure above 4000 in %s", cur()->name);
    return g_nextreg++;
}

static void add_var_ex(const char *name, int slot, int kind, int boxed, int env) {
    if (g_nvar == g_varcap) {
        g_varcap = g_varcap ? g_varcap * 2 : 16;
        g_var = (Var *)xrealloc(g_var, (size_t)g_varcap * sizeof(Var));
    }
    g_var[g_nvar].name = xstrdup(name);
    g_var[g_nvar].slot = slot;
    g_var[g_nvar].kind = kind;
    g_var[g_nvar].boxed = boxed;
    g_var[g_nvar].env = env;
    g_nvar++;
}

static int find_var_ex(const char *name, Var *out) {
    for (int i = g_nvar - 1; i >= 0; i--)
        if (strcmp(g_var[i].name, name) == 0) { if (out) *out = g_var[i]; return 1; }
    return 0;
}

/* ------------------------------------------- capture analysis (token level)
   Which names must live in a heap box? A name declared in this function that is
   mentioned anywhere inside a nested function body. The scan is deliberately
   coarse - it takes every identifier inside a nested body, including property
   names and the nested function's own locals - because over-approximating only
   costs an unused box, while under-approximating would leave a child reading a
   slot nobody boxed. */

static int tok_text_is(const Tok *t, const char *s) {
    return t->kind == T_ID && strcmp(t->text, s) == 0;
}

static int kw_reserved(const char *s) {
    static const char *kw[] = {
        "fn", "let", "if", "else", "while", "for", "in", "return", "from",
        "import", "true", "false", "int", "string", "bool", "void", "array", "map", NULL
    };
    for (int i = 0; kw[i]; i++) if (strcmp(kw[i], s) == 0) return 1;
    return 0;
}

static int brace_match(const Tok *t, int from, int ntok) {
    int d = 0;
    for (int i = from; i < ntok; i++) {
        if (t[i].kind != T_PUNCT) continue;
        if (!strcmp(t[i].text, "{")) d++;
        else if (!strcmp(t[i].text, "}")) { d--; if (d == 0) return i; }
    }
    return -1;
}

/* the '{' that opens the body of the `fn` whose header starts at `from` */
static int fn_body_open(const Tok *t, int from, int ntok) {
    int paren = 0;
    for (int i = from; i < ntok; i++) {
        if (t[i].kind != T_PUNCT) continue;
        if (!strcmp(t[i].text, "(")) paren++;
        else if (!strcmp(t[i].text, ")")) paren--;
        else if (!strcmp(t[i].text, "{")) return paren == 0 ? i : -1;
        else if (!strcmp(t[i].text, "}")) return -1;
    }
    return -1;
}

static int name_in(char **list, int n, const char *name) {
    for (int i = 0; i < n; i++) if (strcmp(list[i], name) == 0) return 1;
    return 0;
}

static void name_add(char ***list, int *n, const char *name) {
    if (name_in(*list, *n, name)) return;
    *list = (char **)xrealloc(*list, (size_t)(*n + 1) * sizeof(char *));
    (*list)[(*n)++] = xstrdup(name);
}

/* declared names in [from,to): `let x`, `for x in`, `fn x` */
static void collect_declared(int from, int to, char ***out, int *nout) {
    for (int i = from; i < to; i++) {
        if (g_tok[i].kind != T_ID) continue;
        if (!strcmp(g_tok[i].text, "let") || !strcmp(g_tok[i].text, "for") ||
            !strcmp(g_tok[i].text, "fn")) {
            if (i + 1 < to && g_tok[i + 1].kind == T_ID) name_add(out, nout, g_tok[i + 1].text);
        }
    }
}

/* every identifier that sits inside a nested function body in [from,to) */
static void collect_nested_uses(int from, int to, char ***out, int *nout) {
    for (int i = from; i < to; i++) {
        if (!tok_text_is(&g_tok[i], "fn")) continue;
        int b = fn_body_open(g_tok, i + 1, to);
        if (b < 0) continue;
        int e = brace_match(g_tok, b, to);
        if (e < 0) continue;
        for (int j = b + 1; j < e; j++)
            if (g_tok[j].kind == T_ID) name_add(out, nout, g_tok[j].text);
        i = e;                       /* deeper functions are inside this range */
    }
}

static int is_captured(const char *name) {
    return g_ctx && name_in(g_ctx->caps, g_ctx->ncaps, name);
}

/* lookup in a *parked* (not active) function's name table */
static int parked_find(FnCtx *c, const char *name, Var *out) {
    for (int i = c->nvars - 1; i >= 0; i--)
        if (strcmp(c->vars[i].name, name) == 0) { if (out) *out = c->vars[i]; return 1; }
    return 0;
}

/* A nested function sees an enclosing name as an upvalue. Every such name is
   resolved *before* the body is generated: the CLOSURE instruction's capture
   count is then fixed, and boxes allocated while the body runs take env slots
   above it, so the two kinds of env slot can never collide. */
static void presolve_upvalues(FnCtx *c, int from, int to) {
    Fn *f = &g_fn[c->fnIdx];
    char **cand = NULL; int ncand = 0;
    for (int i = from; i < to; i++) {
        if (g_tok[i].kind != T_ID || kw_reserved(g_tok[i].text)) continue;
        if (name_in(cand, ncand, g_tok[i].text)) continue;
        name_add(&cand, &ncand, g_tok[i].text);

        if (!c->parent) continue;                  /* top level has no enclosing scope */
        Var v;
        if (!parked_find(c->parent, g_tok[i].text, &v)) continue;
        int operand;
        if (v.kind == 1) {
            operand = v.slot;                      /* the parent's own env slot */
        } else if (v.boxed) {
            operand = v.env;
        } else {
            die("capture of '%s': the enclosing scope did not keep it in a box "
                "(internal: pre-analysis disagreed with the body)", g_tok[i].text);
            operand = 0;
        }
        if (f->nup >= 16) die("too many captured names in '%s' (limit 16)", f->name);
        f->upname[f->nup] = xstrdup(g_tok[i].text);
        f->upslot[f->nup] = operand;
        add_var_ex(g_tok[i].text, f->nup, 1, 0, f->nup);
        f->nup++;
    }
    for (int i = 0; i < ncand; i++) free(cand[i]);
    free(cand);
}

/* Descend into a function body: park the enclosing table, start a fresh one,
   then fix the capture set and the upvalue list before a single instruction of
   the body is emitted. */
static FnCtx *ctx_enter(int fnIdx, int bodyOpen) {
    int close = brace_match(g_tok, bodyOpen, g_ntok);
    if (close < 0) die("unterminated function body");

    FnCtx *c = (FnCtx *)xmalloc(sizeof(FnCtx));
    memset(c, 0, sizeof(*c));
    c->parent = g_ctx;
    c->fnIdx = fnIdx;
    if (g_ctx) ctx_park(g_ctx);
    g_ctx = c;
    g_var = NULL; g_nvar = 0; g_varcap = 0;
    g_nextreg = 0; g_cur = fnIdx;
    g_fn[fnIdx].nup = 0;
    g_fn[fnIdx].nbox = 0;

    {
        char **decl = NULL; int nd = 0;
        char **used = NULL; int nu = 0;
        collect_declared(bodyOpen + 1, close, &decl, &nd);
        /* parameters are declarations too: a captured parameter needs a box */
        {
            int p = bodyOpen - 1;
            while (p > 0 && !(g_tok[p].kind == T_PUNCT && !strcmp(g_tok[p].text, "("))) p--;
            int expect_name = 1;
            for (int i = p + 1; i < bodyOpen; i++) {
                if (g_tok[i].kind == T_PUNCT && !strcmp(g_tok[i].text, ",")) { expect_name = 1; continue; }
                if (g_tok[i].kind == T_PUNCT && !strcmp(g_tok[i].text, ")")) break;
                if (expect_name && g_tok[i].kind == T_ID) { name_add(&decl, &nd, g_tok[i].text); expect_name = 0; }
            }
        }
        collect_nested_uses(bodyOpen + 1, close, &used, &nu);
        for (int i = 0; i < nd; i++)
            if (name_in(used, nu, decl[i])) name_add(&c->caps, &c->ncaps, decl[i]);
        for (int i = 0; i < nd; i++) free(decl[i]);
        free(decl);
        for (int i = 0; i < nu; i++) free(used[i]);
        free(used);
    }
    presolve_upvalues(c, bodyOpen + 1, close);
    c->started = 1;
    return c;
}

static void ctx_leave(void) {
    FnCtx *c = g_ctx;
    if (!c) return;
    for (int i = 0; i < g_nvar; i++) free(g_var[i].name);
    free(g_var);
    g_var = NULL; g_nvar = 0; g_varcap = 0;
    for (int i = 0; i < c->ncaps; i++) free(c->caps[i]);
    free(c->caps);
    g_ctx = c->parent;
    if (g_ctx) ctx_restore(g_ctx);
    free(c);
}

/* declare a local; a name the capture analysis flagged gets a box, and every
   later access to it in this function goes through the box instead of the slot */
static int declare_local(const char *name) {
    /* slot numbering counts LOCALS only: the upvalue entries that
       presolve_upvalues already put in this table carry kind 1 and their own
       env slot, so letting them advance the local counter would push every
       parameter and `let` one slot too far (the VM fills locals[0..] with the
       arguments, so a parameter must live exactly at its ordinal). */
    int slot = g_ctx->nlocs++;
    if (is_captured(name)) {
        Fn *f = &g_fn[g_cur];
        int env = f->nup + f->nbox++;
        add_var_ex(name, slot, 0, 1, env);
    } else {
        add_var_ex(name, slot, 0, 0, -1);
    }
    return slot;
}

static void emit_box_local(int slot, int env) {
    fn_push_instr(OP_BOX_LOCAL, slot, env, 0, 2);
}

/* ------------------------------------------------------------ global table */

/* A top-level `let g = e` owns a global slot, not a local one. Globals are
   numbered in module order and then in declaration order inside each module
   (D-M4/R-85), so a module's globals form one contiguous segment. A global is
   readable from any function of its own module but carries null until its
   initialiser has run; another module sees it only through `from ... import`. */
typedef struct { char *name; int mod; } Global;
static Global *g_glob = NULL;
static int  g_nglob = 0, g_globcap = 0;

static int add_global(int mod, const char *name) {
    if (g_nglob == g_globcap) {
        g_globcap = g_globcap ? g_globcap * 2 : 8;
        g_glob = (Global *)xrealloc(g_glob, (size_t)g_globcap * sizeof(Global));
    }
    g_glob[g_nglob].name = xstrdup(name);
    g_glob[g_nglob].mod = mod;
    return g_nglob++;
}

static int lookup_global_in(int mod, const char *name) {
    for (int i = 0; i < g_nglob; i++)
        if (g_glob[i].mod == mod && strcmp(g_glob[i].name, name) == 0) return i;
    return -1;
}

/* ------------------------------------------------------------ token access */

static Tok *peek(void) { return &g_tok[g_pos]; }
static Tok *peek_at(int k) { return &g_tok[g_pos + k]; }
static void advance(void) { if (g_tok[g_pos].kind != T_EOF) g_pos++; }

static int is_punct(const char *s) {
    return peek()->kind == T_PUNCT && strcmp(peek()->text, s) == 0;
}
static int is_id(const char *s) {
    return peek()->kind == T_ID && strcmp(peek()->text, s) == 0;
}
static void expect_punct(const char *s) {
    if (!is_punct(s)) die("expected '%s' but found '%s'", s,
                          peek()->kind == T_EOF ? "<eof>" : (peek()->text ? peek()->text : "?"));
    advance();
}
static void expect_id(char *out, size_t outsz) {
    if (peek()->kind != T_ID) die("expected an identifier but found '%s'",
                                  peek()->kind == T_EOF ? "<eof>" : (peek()->text ? peek()->text : "?"));
    snprintf(out, outsz, "%s", peek()->text);
    advance();
}

static const char *tok_desc(Tok *t) {
    switch (t->kind) {
        case T_EOF:   return "<eof>";
        case T_ID:    return t->text;
        case T_STR:   return "<string>";
        case T_INT:   return "<int>";
        default:      return t->text ? t->text : "<punct>";
    }
}

/* ---------------------------------------------------------------- parsing  */

static int  parse_expr(void);
static void parse_block(void);

/* Name resolution is module-scoped (D-M3/R-82): a name is visible because the
   module declares it or imported it, never because some other module happens to
   declare it. The import binding is resolved once, after every module's symbols
   are known, and then read straight from the table. */
static int fn_own(int mod, const char *name) {
    Module *m = &g_mod[mod];
    for (int i = 0; i < m->nfns; i++)
        if (strcmp(m->fns[i].name, name) == 0) return m->fns[i].fnIdx;
    return -1;
}

static int bind_add(int mod, const char *name, int kind, int idx) {
    Module *m = &g_mod[mod];
    for (int i = 0; i < m->nbinds; i++)
        if (strcmp(m->binds[i].name, name) == 0)
            die("name '%s' is imported twice", name);
    if (m->nbinds == m->bindcap) {
        m->bindcap = m->bindcap ? m->bindcap * 2 : 4;
        m->binds = (Bind *)xrealloc(m->binds, (size_t)m->bindcap * sizeof(Bind));
    }
    m->binds[m->nbinds].name = xstrdup(name);
    m->binds[m->nbinds].kind = kind;
    m->binds[m->nbinds].idx = idx;
    return m->nbinds++;
}

static int bind_lookup(int mod, const char *name, int kind) {
    Module *m = &g_mod[mod];
    for (int i = 0; i < m->nbinds; i++)
        if (m->binds[i].kind == kind && strcmp(m->binds[i].name, name) == 0)
            return m->binds[i].idx;
    return -1;
}

static int resolve_fn(const char *name) {
    int idx = fn_own(g_curmod, name);
    if (idx >= 0) return idx;
    return bind_lookup(g_curmod, name, 0);
}

static int resolve_global(const char *name) {
    int idx = lookup_global_in(g_curmod, name);
    if (idx >= 0) return idx;
    return bind_lookup(g_curmod, name, 1);
}

/* Read a name into a fresh register. Locals that were boxed, and upvalues, go
   through the closure environment; everything else keeps the old slot paths. */
static int emit_read_name(const char *name) {
    Var v;
    int r = newreg();
    if (find_var_ex(name, &v)) {
        if (v.kind == 1) fn_push_instr(OP_GET_UPVALUE, r, v.slot, 0, 2);
        else if (v.boxed) fn_push_instr(OP_GET_UPVALUE, r, v.env, 0, 2);
        else fn_push_instr(OP_LOAD_VAR, r, v.slot, 0, 2);
        return r;
    }
    int gi = resolve_global(name);
    if (gi >= 0) { fn_push_instr(OP_LOAD_GLOBAL, r, gi, 0, 2); return r; }
    if (g_ctx && g_ctx->parent)
        die("capture of undeclared name '%s': a nested function can only close over "
            "names its enclosing scope has already declared", name);
    die("undefined variable '%s' (no local and no top-level let of that name)", name);
    return 0;
}

static void emit_write_name(const char *name, int reg) {
    Var v;
    if (find_var_ex(name, &v)) {
        if (v.kind == 1) fn_push_instr(OP_SET_UPVALUE, v.slot, reg, 0, 2);
        else if (v.boxed) fn_push_instr(OP_SET_UPVALUE, v.env, reg, 0, 2);
        else fn_push_instr(OP_STORE_VAR, v.slot, reg, 0, 2);
        return;
    }
    int gi = resolve_global(name);
    if (gi >= 0) { fn_push_instr(OP_STORE_GLOBAL, gi, reg, 0, 2); return; }
    die("assignment to undefined variable '%s'", name);
}

/* Is this name a value this function can call through a register? Locals,
   upvalues and globals always are (a global may hold a closure just as well as
   a local can); a module function is called directly instead. */
static int name_is_value(const char *name) {
    Var v;
    if (find_var_ex(name, &v)) return 1;
    return resolve_global(name) >= 0;
}

static int gen_indirect_call(int calleeReg) {
    int argc = 0;
    expect_punct("(");
    if (!is_punct(")")) {
        for (;;) {
            int r = parse_expr();
            fn_push_instr(OP_PUSH, r, 0, 0, 1);
            argc++;
            if (is_punct(",")) { advance(); continue; }
            break;
        }
    }
    expect_punct(")");
    int dst = newreg();
    fn_push_instr(OP_CALL, dst, calleeReg + 100000, argc, 3);
    return dst;
}

static void skip_type_annotation(void) {
    if (!is_punct(":")) return;
    advance();
    if (peek()->kind != T_ID) die("expected a type name after ':'");
    advance();
}

static int gen_call_args_and_emit(int fnIdx) {
    int argc = 0;
    expect_punct("(");
    if (!is_punct(")")) {
        for (;;) {
            int r = parse_expr();
            fn_push_instr(OP_PUSH, r, 0, 0, 1);
            argc++;
            if (is_punct(",")) { advance(); continue; }
            break;
        }
    }
    expect_punct(")");
    int dst = newreg();
    fn_push_instr(OP_CALL, dst, fnIdx, argc, 3);
    return dst;
}

/* ------------------------------------------------------------- builtins
   The numbers below are the VM's dispatch indices, not ours to invent. Each one
   must match cg_getBuiltinIndex in compiler/codegen.tll; run-genesis.ps1 gate 2b
   re-derives them from that file every run, so a silent drift here fails the
   build instead of producing a program that calls the wrong C function.

   Only modules whose arguments this compiler can already express are listed.
   A name outside this table is a compile error, not a runtime surprise. */
typedef struct { const char *mod; const char *name; int idx; } Builtin;

static const Builtin g_builtins[] = {
    { "math",     "sqrt",        5 },
    { "math",     "abs",         6 },
    { "math",     "floor",       7 },
    { "math",     "ceil",        8 },
    { "math",     "round",       9 },
    { "math",     "min",        10 },
    { "math",     "max",        11 },
    { "math",     "pow",        12 },
    { "strings",  "length",     24 },
    { "strings",  "toUpper",    25 },
    { "strings",  "toLower",    26 },
    { "strings",  "trim",       27 },
    { "strings",  "contains",   32 },
    { "strings",  "startsWith", 33 },
    { "strings",  "endsWith",   34 },
    { "strings",  "substring",  35 },
    { "strings",  "replace",    36 },
    { "strings",  "repeat",     38 },
    { "strings",  "charAt",     41 },
    { "arrays",   "length",     49 },
    { "arrays",   "get",        50 },
    { "arrays",   "push",       51 },
    { "arrays",   "pop",        52 },
    { "arrays",   "range",      71 },
    { "convert",  "toInt",      72 },
    { "convert",  "toFloat",    73 },
    { "convert",  "toBool",     75 },
    { "convert",  "typeOf",     78 },
    { "fs",       "readFile",   79 },
    { "fs",       "writeFile",  80 },
    { "fs",       "appendFile", 81 },
    { "fs",       "exists",     82 },
};

static int builtin_index(const char *mod, const char *fn) {
    for (size_t i = 0; i < sizeof(g_builtins) / sizeof(g_builtins[0]); i++)
        if (strcmp(g_builtins[i].mod, mod) == 0 && strcmp(g_builtins[i].name, fn) == 0)
            return g_builtins[i].idx;
    return -1;
}

/* mod.fn(a, b) lowers to: evaluate each argument in source order and PUSH it,
   then LOAD_BUILTIN into a scratch register, then an indirect CALL whose callee
   operand is that register plus 100000 (the VM's indirect marker). */
static int gen_builtin_call(int idx) {
    int argc = 0;
    expect_punct("(");
    if (!is_punct(")")) {
        for (;;) {
            int r = parse_expr();
            fn_push_instr(OP_PUSH, r, 0, 0, 1);
            argc++;
            if (is_punct(",")) { advance(); continue; }
            break;
        }
    }
    expect_punct(")");
    int fnReg = newreg();
    fn_push_instr(OP_LOAD_BUILTIN, fnReg, idx, 0, 2);
    int dst = newreg();
    fn_push_instr(OP_CALL, dst, fnReg + 100000, argc, 3);
    return dst;
}

/* Calls a builtin whose single argument is already in a register. `for x in a`
   needs this for arrays.length(a); parsing from tokens would re-evaluate `a`. */
static int emit_builtin_call_reg(int idx, int argReg) {
    fn_push_instr(OP_PUSH, argReg, 0, 0, 1);
    int fnReg = newreg();
    fn_push_instr(OP_LOAD_BUILTIN, fnReg, idx, 0, 2);
    int dst = newreg();
    fn_push_instr(OP_CALL, dst, fnReg + 100000, 1, 3);
    return dst;
}

/* primary: literal, variable, call, builtin call, array literal, parenthesised */
static int parse_primary(void) {
    Tok *t = peek();

    if (is_punct("{")) {
        /* { key: value, ... } : push key then value per pair (MAKE_MAP pops the
           value first, then the key), keys are identifiers or string literals. */
        advance();
        int pairs = 0;
        if (!is_punct("}")) {
            for (;;) {
                int k;
                if (peek()->kind == T_ID || peek()->kind == T_STR) {
                    int ci = const_add(C_STR, 0, peek()->text);
                    k = newreg();
                    fn_push_instr(OP_LOAD_CONST, k, ci, 0, 2);
                    advance();
                } else {
                    die("map key must be an identifier or a string literal");
                }
                fn_push_instr(OP_PUSH, k, 0, 0, 1);
                expect_punct(":");
                int v = parse_expr();
                fn_push_instr(OP_PUSH, v, 0, 0, 1);
                pairs++;
                if (is_punct(",")) { advance(); continue; }
                break;
            }
        }
        expect_punct("}");
        int dst = newreg();
        fn_push_instr(OP_MAKE_MAP, dst, pairs, 0, 2);
        return dst;
    }
    if (is_punct("[")) {
        /* [e1, e2, ...] : evaluate in source order and PUSH each; MAKE_ARRAY pops
           in reverse and unshifts, so source order comes out as index order. */
        advance();
        int count = 0;
        if (!is_punct("]")) {
            for (;;) {
                int r = parse_expr();
                fn_push_instr(OP_PUSH, r, 0, 0, 1);
                count++;
                if (is_punct(",")) { advance(); continue; }
                break;
            }
        }
        expect_punct("]");
        int dst = newreg();
        fn_push_instr(OP_MAKE_ARRAY, dst, count, 0, 2);
        return dst;
    }

    if (t->kind == T_INT) {
        int idx = const_add(C_INT, t->ival, NULL);
        int r = newreg();
        fn_push_instr(OP_LOAD_CONST, r, idx, 0, 2);
        advance();
        return r;
    }
    if (t->kind == T_STR) {
        int idx = const_add(C_STR, 0, t->text);
        int r = newreg();
        fn_push_instr(OP_LOAD_CONST, r, idx, 0, 2);
        advance();
        return r;
    }
    if (is_punct("(")) {
        advance();
        int r = parse_expr();
        expect_punct(")");
        return r;
    }
    if (is_id("true") || is_id("false")) {
        int idx = const_add(C_BOOL, is_id("true") ? 1 : 0, NULL);
        int r = newreg();
        fn_push_instr(OP_LOAD_CONST, r, idx, 0, 2);
        advance();
        return r;
    }
    if (t->kind == T_ID) {
        char name[128];
        snprintf(name, sizeof(name), "%s", t->text);
        advance();

        /* module-qualified call: io.println(x), convert.toString(x) */
        if (is_punct(".")) {
            advance();
            char prop[128];
            expect_id(prop, sizeof(prop));
            if (!is_punct("(")) die("%s.%s used as a value is outside TLL-1", name, prop);
            if (strcmp(name, "io") == 0 && (strcmp(prop, "println") == 0 || strcmp(prop, "print") == 0)) {
                advance();
                int r = parse_expr();
                expect_punct(")");
                fn_push_instr(strcmp(prop, "println") == 0 ? OP_PRINTLN : OP_PRINT, r, 0, 0, 1);
                return r;
            }
            if (strcmp(name, "convert") == 0 && strcmp(prop, "toString") == 0) {
                advance();
                int r = parse_expr();
                expect_punct(")");
                int empty = const_add(C_STR, 0, "");
                int e = newreg(), dst = newreg();
                fn_push_instr(OP_LOAD_CONST, e, empty, 0, 2);
                fn_push_instr(OP_CONCAT, dst, e, r, 3);
                return dst;
            }
            int bidx = builtin_index(name, prop);
            if (bidx >= 0) return gen_builtin_call(bidx);
            die("builtin %s.%s is outside TLL-1", name, prop);
        }

        if (is_punct("(")) {
            if (name_is_value(name)) return gen_indirect_call(emit_read_name(name));
            int idx = resolve_fn(name);
            if (idx < 0) die("call to undefined function '%s'", name);
            return gen_call_args_and_emit(idx);
        }

        /* a top-level function name used as a value: materialise it with a
           CLOSURE of zero captures (the VM builds a TLL_FUNCTION with a null
           env), so `let f = double` and `apply(double, 21)` behave like the
           nested-function case. A module-level function has no upvalues, so the
           capture count is always 0 here. */
        {
            Var dummy;
            if (!find_var_ex(name, &dummy)) {
                int idx = resolve_fn(name);
                if (idx >= 0) {
                    int ops[3];
                    int d = newreg();
                    ops[0] = d;
                    ops[1] = idx;
                    ops[2] = 0;
                    fn_push_ops(OP_CLOSURE, ops, 3);
                    return d;
                }
            }
        }

        return emit_read_name(name);
    }
    die("unexpected %s in expression", tok_desc(t));
    return 0;
}

/* postfix: base[i] -> INDEX_GET(dst, base, index); chains so a[i][j] works once
   the inner value is itself an array. */
static int parse_postfix(void) {
    int base = parse_primary();
    while (is_punct("[")) {
        advance();
        int idx = parse_expr();
        expect_punct("]");
        int dst = newreg();
        fn_push_instr(OP_INDEX_GET, dst, base, idx, 3);
        base = dst;
    }
    return base;
}

static int parse_unary(void) {
    if (is_punct("-")) {
        advance();
        int a = parse_unary();
        int r = newreg();
        fn_push_instr(OP_NEG, r, a, 0, 2);
        return r;
    }
    if (is_punct("!")) {
        advance();
        int a = parse_unary();
        int r = newreg();
        fn_push_instr(OP_NOT, r, a, 0, 2);
        return r;
    }
    return parse_postfix();
}

/* one binary level: kind_of_operator -> emit op r1 = r2 OP r3 */
static int parse_binary_level(int level);

static int binary_op_for(const char *p) {
    if (!strcmp(p, "*")) return OP_MUL;
    if (!strcmp(p, "/")) return OP_DIV;
    if (!strcmp(p, "%")) return OP_MOD;
    if (!strcmp(p, "+")) return OP_ADD;
    if (!strcmp(p, "-")) return OP_SUB;
    if (!strcmp(p, "<")) return OP_LT;
    if (!strcmp(p, ">")) return OP_GT;
    if (!strcmp(p, "<=")) return OP_LE;
    if (!strcmp(p, ">=")) return OP_GE;
    if (!strcmp(p, "==")) return OP_EQ;
    if (!strcmp(p, "!=")) return OP_NEQ;
    if (!strcmp(p, "&&")) return OP_AND;
    if (!strcmp(p, "||")) return OP_OR;
    return -1;
}

/* 0 (loosest): ||   1: &&   2: == !=   3: < > <= >=   4: + -   5: * / %

   R-70/R-71: && and || short-circuit. OP_AND/OP_OR in the VM evaluate both
   operands, so the seed lowers a chain to jumps instead: the right side is
   simply not emitted on the path that already decided the result. Both paths
   converge on ONE register holding a bool, so the value is still a bool. */
static int parse_logic_chain(int is_and, int operandLevel) {
    const char *op = is_and ? "&&" : "||";
    int left = parse_binary_level(operandLevel);
    if (!is_punct(op)) return left;      /* not a chain: pass the operand through */

    int dst = newreg();
    int ends[64], nends = 0;
    int r = left;

    while (is_punct(is_and ? "&&" : "||")) {
        int jf = cur()->len;
        fn_push_instr(OP_JMP_IF_FALSE, r, 0, 0, 2);       /* patched below */
        if (!is_and) {
            int ti = const_add(C_BOOL, 1, NULL);
            fn_push_instr(OP_LOAD_CONST, dst, ti, 0, 2);  /* truthy -> true  */
            ends[nends++] = cur()->len;
            fn_push_instr(OP_JMP, 0, 0, 0, 1);
            cur()->code[jf].ops[1] = cur()->len;          /* falsey -> next  */
        } else {
            ends[nends++] = jf;                           /* falsey -> false */
        }
        advance();
        r = parse_binary_level(operandLevel);
    }

    int jfLast = cur()->len;
    fn_push_instr(OP_JMP_IF_FALSE, r, 0, 0, 2);
    int ti = const_add(C_BOOL, 1, NULL);
    fn_push_instr(OP_LOAD_CONST, dst, ti, 0, 2);
    int jend = cur()->len;
    fn_push_instr(OP_JMP, 0, 0, 0, 1);

    int lfalse = cur()->len;
    int fi = const_add(C_BOOL, 0, NULL);
    fn_push_instr(OP_LOAD_CONST, dst, fi, 0, 2);

    cur()->code[jfLast].ops[1] = lfalse;
    for (int i = 0; i < nends; i++) {
        if (is_and) cur()->code[ends[i]].ops[1] = lfalse;   /* JMP_IF_FALSE -> false */
        else        cur()->code[ends[i]].ops[0] = cur()->len; /* JMP -> after false    */
    }
    cur()->code[jend].ops[0] = cur()->len;
    return dst;
}

static int parse_binary_level(int level) {
    static const char *sets[6][5] = {
        { "||", NULL, NULL, NULL, NULL },
        { "&&", NULL, NULL, NULL, NULL },
        { "==", "!=", NULL, NULL, NULL },
        { "<", ">", "<=", ">=", NULL },
        { "+", "-", NULL, NULL, NULL },
        { "*", "/", "%", NULL, NULL }
    };
    if (level == 0) return parse_logic_chain(0, 1);
    if (level == 1) return parse_logic_chain(1, 2);
    if (level == 6) return parse_unary();
    int left = parse_binary_level(level + 1);
    for (;;) {
        const char *match = NULL;
        for (int i = 0; i < 5; i++) {
            if (!sets[level][i]) continue;
            if (is_punct(sets[level][i])) { match = sets[level][i]; break; }
        }
        if (!match) return left;
        advance();
        int right = parse_binary_level(level + 1);
        int op = binary_op_for(match);
        int dst = newreg();
        fn_push_instr(op, dst, left, right, 3);
        left = dst;
    }
}

static int parse_expr(void) { return parse_binary_level(0); }

/* Called when the current token is an identifier and the next one is '['.
   Returns 1 only if the matching ']' is immediately followed by '=', i.e. the
   statement is `name[...] = value`. Scanning instead of committing keeps
   `name[i]` usable as an ordinary expression elsewhere. */
static int index_assign_ahead(void) {
    int depth = 0;
    for (int k = 1; ; k++) {
        Tok *t = peek_at(k);
        if (t->kind == T_EOF) return 0;
        if (t->kind != T_PUNCT) continue;
        if (!strcmp(t->text, "[") || !strcmp(t->text, "(")) depth++;
        else if (!strcmp(t->text, "]") || !strcmp(t->text, ")")) {
            depth--;
            if (depth == 0) {
                Tok *n = peek_at(k + 1);
                return n->kind == T_PUNCT && !strcmp(n->text, "=");
            }
        }
    }
}

static void parse_stmt(void) {
    if (is_id("let")) {
        advance();
        char name[128];
        expect_id(name, sizeof(name));
        skip_type_annotation();
        expect_punct("=");
        int r = parse_expr();
        int slot = declare_local(name);   /* boxed iff a nested function closes over it */
        fn_push_instr(OP_STORE_VAR, slot, r, 0, 2);
        {
            Var v;
            find_var_ex(name, &v);
            /* box at the declaration site, not at the closure: a declaration
               inside a loop then re-boxes once per iteration (D-C5), while one
               outside the loop stays a single shared cell (D-C2). */
            if (v.kind == 0 && v.boxed) emit_box_local(slot, v.env);
        }
        if (is_punct(";")) advance();
        return;
    }
    if (is_id("return")) {
        advance();
        int r;
        if (is_punct("}") || is_punct(";") || peek()->kind == T_EOF) {
            int idx = const_add(C_NULL, 0, NULL);
            r = newreg();
            fn_push_instr(OP_LOAD_CONST, r, idx, 0, 2);
        } else {
            r = parse_expr();
        }
        if (is_punct(";")) advance();
        fn_push_instr(OP_RET, r, 0, 0, 1);
        return;
    }
    if (is_id("if")) {
        advance();
        int cond = parse_expr();
        int jf = cur()->len;
        fn_push_instr(OP_JMP_IF_FALSE, cond, 0, 0, 2);
        parse_block();
        if (is_id("else")) {
            advance();
            int jend = cur()->len;
            fn_push_instr(OP_JMP, 0, 0, 0, 1);
            cur()->code[jf].ops[1] = cur()->len;     /* false -> else body */
            if (is_id("if")) {
                parse_stmt();                        /* else-if chains */
            } else {
                parse_block();
            }
            cur()->code[jend].ops[0] = cur()->len;    /* then -> after else  */
        } else {
            cur()->code[jf].ops[1] = cur()->len;     /* false -> after if    */
        }
        return;
    }
    if (is_id("while")) {
        advance();
        int start = cur()->len;
        int cond = parse_expr();
        int jf = cur()->len;
        fn_push_instr(OP_JMP_IF_FALSE, cond, 0, 0, 2);
        parse_block();
        fn_push_instr(OP_JMP, start, 0, 0, 1);
        cur()->code[jf].ops[1] = cur()->len;
        return;
    }

    /* for x in arr { body } -- lowered to an index loop, no new opcode:
         idx = 0
       loop:
         if !(idx < arrays.length(arr)) goto end
         x = arr[idx]
         body
         idx = idx + 1
         goto loop
       The array expression is evaluated once, before the loop. */
    if (is_id("for")) {
        advance();
        char var[128];
        expect_id(var, sizeof(var));
        if (!is_id("in")) die("expected 'in' after the for-variable '%s'", var);
        advance();
        int arrReg = parse_expr();

        int savedVars = g_nvar;          /* R-72: the loop variable is block-local */
        int savedLocs = g_ctx->nlocs;
        int elemSlot = declare_local(var);
        Var ev0;
        find_var_ex(var, &ev0);
        char ctr[64];
        snprintf(ctr, sizeof(ctr), "$for%d", g_loopseq++);
        int ctrSlot = g_ctx->nlocs++;
        add_var_ex(ctr, ctrSlot, 0, 0, -1);

        int z = newreg();
        int zi = const_add(C_INT, 0, NULL);
        fn_push_instr(OP_LOAD_CONST, z, zi, 0, 2);
        fn_push_instr(OP_STORE_VAR, ctrSlot, z, 0, 2);

        int start = cur()->len;
        int c = newreg();
        fn_push_instr(OP_LOAD_VAR, c, ctrSlot, 0, 2);
        int lenReg = emit_builtin_call_reg(builtin_index("arrays", "length"), arrReg);
        int lt = newreg();
        fn_push_instr(OP_LT, lt, c, lenReg, 3);
        int jf = cur()->len;
        fn_push_instr(OP_JMP_IF_FALSE, lt, 0, 0, 2);

        int i2 = newreg();
        fn_push_instr(OP_LOAD_VAR, i2, ctrSlot, 0, 2);
        int ev = newreg();
        fn_push_instr(OP_INDEX_GET, ev, arrReg, i2, 3);
        fn_push_instr(OP_STORE_VAR, elemSlot, ev, 0, 2);
        /* a captured loop variable gets a fresh box every iteration (D-C5), so
           closures made in different iterations never share one cell */
        if (ev0.kind == 0 && ev0.boxed) emit_box_local(elemSlot, ev0.env);

        parse_block();

        int c2 = newreg();
        fn_push_instr(OP_LOAD_VAR, c2, ctrSlot, 0, 2);
        int one = newreg();
        int oi = const_add(C_INT, 1, NULL);
        fn_push_instr(OP_LOAD_CONST, one, oi, 0, 2);
        int sum = newreg();
        fn_push_instr(OP_ADD, sum, c2, one, 3);
        fn_push_instr(OP_STORE_VAR, ctrSlot, sum, 0, 2);
        fn_push_instr(OP_JMP, start, 0, 0, 1);
        cur()->code[jf].ops[1] = cur()->len;
        g_nvar = savedVars;
        g_ctx->nlocs = savedLocs;
        return;
    }
    /* nested function: `fn inner(x) -> int { ... }` declares a local that holds
       a closure. The slot is registered before the body is parsed so the body can
       call itself (recursion closes over the box the parent creates below). */
    if (is_id("fn")) {
        advance();
        char nname[128];
        expect_id(nname, sizeof(nname));
        int bodyOpen = fn_body_open(g_tok, g_pos, g_ntok);
        if (bodyOpen < 0) die("expected '{' to open the body of nested function '%s'", nname);

        int slot = declare_local(nname);           /* boxed iff something closes over it */
        Var nv;
        find_var_ex(nname, &nv);

        char internal[256];
        snprintf(internal, sizeof(internal), "%s__%s", cur()->name, nname);
        int fi = fn_new(internal, 0);

        ctx_enter(fi, bodyOpen);
        expect_punct("(");
        int params = 0;
        if (!is_punct(")")) {
            for (;;) {
                char pname[128];
                expect_id(pname, sizeof(pname));
                skip_type_annotation();
                declare_local(pname);
                params++;
                if (is_punct(",")) { advance(); continue; }
                break;
            }
        }
        expect_punct(")");
        g_fn[fi].paramCount = params;
        if (is_punct("->")) {
            advance();
            if (peek()->kind != T_ID) die("expected a return type after '->'");
            advance();
        }
        for (int i = 0; i < g_nvar; i++)
            if (g_var[i].kind == 0 && g_var[i].boxed) emit_box_local(g_var[i].slot, g_var[i].env);
        parse_block();
        {
            Fn *nf = &g_fn[fi];
            if (nf->len == 0 || nf->code[nf->len - 1].op != OP_RET) {
                int idx = const_add(C_NULL, 0, NULL);
                int r = newreg();
                fn_push_instr(OP_LOAD_CONST, r, idx, 0, 2);
                fn_push_instr(OP_RET, r, 0, 0, 1);
            }
            nf->localCount = g_ctx->nlocs;
        }
        ctx_leave();

        /* the closure itself: box first (empty), then CLOSURE captures that box,
           then the box is filled - so a self-reference inside the body reads the
           function value instead of null (D-C4). */
        if (nv.boxed) emit_box_local(slot, nv.env);
        {
            int ops[32];
            int d = newreg();
            ops[0] = d;
            ops[1] = fi;
            ops[2] = g_fn[fi].nup;
            for (int k = 0; k < g_fn[fi].nup; k++) ops[3 + k] = g_fn[fi].upslot[k];
            fn_push_ops(OP_CLOSURE, ops, 3 + g_fn[fi].nup);
            if (nv.boxed) fn_push_instr(OP_SET_UPVALUE, nv.env, d, 0, 2);
            else fn_push_instr(OP_STORE_VAR, slot, d, 0, 2);
        }
        if (is_punct(";")) advance();
        return;
    }
    if (is_id("from") || is_id("import")) die("imports are only allowed at the top level of a module");

    /* indexed assignment:  name[i] = value */
    if (peek()->kind == T_ID && peek_at(1)->kind == T_PUNCT &&
        !strcmp(peek_at(1)->text, "[") && index_assign_ahead()) {
        char name[128];
        snprintf(name, sizeof(name), "%s", peek()->text);
        advance();                                  /* name */
        advance();                                  /* [    */
        int idxr = parse_expr();
        expect_punct("]");
        expect_punct("=");
        int val = parse_expr();
        Var v;
        if (!find_var_ex(name, &v)) die("assignment to undefined variable '%s'", name);
        int obj = emit_read_name(name);
        fn_push_instr(OP_INDEX_SET, obj, idxr, val, 3);   /* INDEX_SET a=obj b=idx c=value */
        if (is_punct(";")) advance();
        return;
    }

    /* assignment to an existing local or upvalue:  name = expr */
    if (peek()->kind == T_ID && peek_at(1)->kind == T_PUNCT && !strcmp(peek_at(1)->text, "=")) {
        char name[128];
        snprintf(name, sizeof(name), "%s", peek()->text);
        Var v;
        int known = find_var_ex(name, &v);
        int gi = known ? -1 : resolve_global(name);
        if (!known && gi < 0) die("assignment to undefined variable '%s'", name);
        advance(); advance();
        int r = parse_expr();
        (void)v;
        emit_write_name(name, r);
        if (is_punct(";")) advance();
        return;
    }

    (void)parse_expr();
    if (is_punct(";")) advance();
}

/* R-72: a block owns the locals declared inside it. Slots are not recycled
   (registers are monotonic), but the NAME table is cut back when the block
   closes, so an inner `let x` shadows the outer x only until `}` and then the
   outer binding is visible again. */
static void parse_block(void) {
    int savedVars = g_nvar;
    int savedLocs = g_ctx ? g_ctx->nlocs : 0;
    expect_punct("{");
    while (!is_punct("}")) {
        if (peek()->kind == T_EOF) die("unterminated block");
        g_line = peek()->line;
        parse_stmt();
    }
    expect_punct("}");
    g_nvar = savedVars;
    if (g_ctx) g_ctx->nlocs = savedLocs;
}

static void parse_function_body(int fnIdx) {
    char name[128];
    expect_id(name, sizeof(name));

    int bodyOpen = fn_body_open(g_tok, g_pos, g_ntok);
    if (bodyOpen < 0) die("expected '{' to open the body of '%s'", name);
    ctx_enter(fnIdx, bodyOpen);

    expect_punct("(");
    int params = 0;
    if (!is_punct(")")) {
        for (;;) {
            char pname[128];
            expect_id(pname, sizeof(pname));
            skip_type_annotation();
            declare_local(pname);            /* slot == params, in order */
            g_fn[fnIdx].paramCount = ++params;
            if (is_punct(",")) { advance(); continue; }
            break;
        }
    }
    expect_punct(")");

    if (is_punct("->")) {           /* return type: parsed, not enforced */
        advance();
        if (peek()->kind != T_ID) die("expected a return type after '->'");
        advance();
    }
    /* a captured parameter must be boxed before the body runs, otherwise the
       first nested closure would capture a slot that is still the plain local */
    for (int i = 0; i < g_nvar; i++)
        if (g_var[i].kind == 0 && g_var[i].boxed) emit_box_local(g_var[i].slot, g_var[i].env);

    parse_block();

    /* a function that falls off the end returns null, never garbage */
    Fn *f = &g_fn[fnIdx];
    if (f->len == 0 || f->code[f->len - 1].op != OP_RET) {
        int idx = const_add(C_NULL, 0, NULL);
        int r = newreg();
        fn_push_instr(OP_LOAD_CONST, r, idx, 0, 2);
        fn_push_instr(OP_RET, r, 0, 0, 1);
    }
    f->localCount = g_ctx->nlocs;      /* the final scan in main() may raise it further */
    ctx_leave();
}

/* --------------------------------------------------------------- top level */

static void prescan_functions(Module *m) {
    int depth = 0;
    for (int i = 0; i < m->ntok; i++) {
        Tok *t = &m->tok[i];
        if (t->kind == T_PUNCT) {
            if (!strcmp(t->text, "{")) depth++;
            else if (!strcmp(t->text, "}")) depth--;
            continue;
        }
        if (depth != 0 || t->kind != T_ID || strcmp(t->text, "fn") != 0) continue;

        /* fn NAME ( params... ) */
        int j = i + 1;
        char name[128];
        g_file = m->path;
        g_line = t->line;
        if (j >= m->ntok || m->tok[j].kind != T_ID) die("expected a function name after 'fn'");
        snprintf(name, sizeof(name), "%s", m->tok[j].text);
        if (m->idx > 0 && strcmp(name, "main") == 0)
            die("'main' is only allowed in the entry module: the VM recognises a module "
                "main by the __mod_*__main name pattern, so two of them leave the exit "
                "code ambiguous (R-87)");
        if (fn_own(m->idx, name) >= 0) die("function '%s' defined twice", name);
        j++;
        if (j >= m->ntok || m->tok[j].kind != T_PUNCT || strcmp(m->tok[j].text, "(") != 0)
            die("expected '(' after function name '%s'", name);
        j++;
        int params = 0;
        int expect_param = 1;
        while (j < m->ntok && m->tok[j].kind != T_EOF) {
            if (m->tok[j].kind == T_PUNCT && !strcmp(m->tok[j].text, ")")) break;
            if (m->tok[j].kind == T_PUNCT && !strcmp(m->tok[j].text, ",")) { expect_param = 1; j++; continue; }
            if (m->tok[j].kind == T_PUNCT && !strcmp(m->tok[j].text, ":")) { j++; j++; continue; }
            if (expect_param) { params++; expect_param = 0; }
            j++;
        }
        /* R-01: the return type is not optional. `fn main() {` is a gap, not sugar. */
        if (!(j < m->ntok && m->tok[j].kind == T_PUNCT && !strcmp(m->tok[j].text, ")")))
            die("expected ')' after the parameters of '%s'", name);
        j++;
        if (!(j < m->ntok && m->tok[j].kind == T_PUNCT && !strcmp(m->tok[j].text, "->")))
            die("function '%s' must declare '-> <type>' (the return type is required)", name);
        j++;
        if (j >= m->ntok || m->tok[j].kind != T_ID) die("expected a return type after '->' in '%s'", name);
        j++;
        if (!(j < m->ntok && m->tok[j].kind == T_PUNCT && !strcmp(m->tok[j].text, "{")))
            die("expected '{' after the return type of '%s'", name);
        if (g_nfn == g_fncap) {
            g_fncap = g_fncap ? g_fncap * 2 : 16;
            g_fn = (Fn *)xrealloc(g_fn, (size_t)g_fncap * sizeof(Fn));
        }
        memset(&g_fn[g_nfn], 0, sizeof(Fn));
        {
            char internal[192];
            snprintf(internal, sizeof(internal), "%s%s", m->prefix, name);
            g_fn[g_nfn].name = xstrdup(internal);
        }
        g_fn[g_nfn].paramCount = params;
        if (m->nfns == m->fncap) {
            m->fncap = m->fncap ? m->fncap * 2 : 8;
            m->fns = (FnSym *)xrealloc(m->fns, (size_t)m->fncap * sizeof(FnSym));
        }
        m->fns[m->nfns].name = xstrdup(name);
        m->fns[m->nfns].fnIdx = g_nfn;
        m->nfns++;
        g_nfn++;
    }
}

static void prescan_globals(Module *m) {
    int depth = 0;
    for (int i = 0; i < m->ntok; i++) {
        Tok *t = &m->tok[i];
        if (t->kind == T_PUNCT) {
            if (!strcmp(t->text, "{")) depth++;
            else if (!strcmp(t->text, "}")) depth--;
            continue;
        }
        if (depth != 0 || t->kind != T_ID || strcmp(t->text, "let") != 0) continue;
        if (i + 1 >= m->ntok || m->tok[i + 1].kind != T_ID) continue;      /* not a declaration */
        g_file = m->path;
        g_line = t->line;
        if (!(i + 2 < m->ntok && m->tok[i + 2].kind == T_PUNCT && !strcmp(m->tok[i + 2].text, "=")))
            die("top-level let '%s' must be initialised (TLL-1 has no uninitialised globals)",
                m->tok[i + 1].text);
        if (lookup_global_in(m->idx, m->tok[i + 1].text) >= 0)
            die("global '%s' declared twice", m->tok[i + 1].text);
        add_global(m->idx, m->tok[i + 1].text);
    }
}

/* Every module gets its own init thunk: `__mod_0__init` for the entry module,
   `__mod_<n>__init` for a dependency. That module's top-level `let`
   initialisers are emitted into it during the module's single pass, so the code
   is written once and in source order. The entry thunk `__mod_0__main` then
   calls the init thunks dependencies-first (descending module index, entry
   last), calls main, and halts - D-M5/R-86. */
static int g_wrapIdx = -1, g_wrapReg = 0, g_mainIdx = -1, g_entryIdx = -1;
static int *g_initIdx = NULL;      /* one init thunk per module */
static int *g_initReg = NULL;      /* that thunk's monotonic register cursor */

static int fn_new(const char *name, int localCount) {
    if (g_nfn == g_fncap) {
        g_fncap = g_fncap ? g_fncap * 2 : 16;
        g_fn = (Fn *)xrealloc(g_fn, (size_t)g_fncap * sizeof(Fn));
    }
    memset(&g_fn[g_nfn], 0, sizeof(Fn));
    g_fn[g_nfn].name = xstrdup(name);
    g_fn[g_nfn].localCount = localCount;
    return g_nfn++;
}

static void create_thunks(void) {
    g_initIdx = (int *)xmalloc((size_t)g_nmod * sizeof(int));
    g_initReg = (int *)xmalloc((size_t)g_nmod * sizeof(int));
    for (int i = 0; i < g_nmod; i++) {
        char name[64];
        if (i == 0) snprintf(name, sizeof(name), "__mod_0__init");
        else snprintf(name, sizeof(name), "%sinit", g_mod[i].prefix);
        g_initIdx[i] = fn_new(name, 1);
        g_initReg[i] = 0;
        g_mod[i].initIdx = g_initIdx[i];
    }
    /* R-01/R-87: main lives in the entry module and nowhere else (a dependency
       defining it was already refused while prescanning functions). */
    g_mainIdx = fn_own(0, "main");
    if (g_mainIdx < 0) die("this program has no fn main() in its entry module - TLL-1 requires one");
    g_wrapIdx = fn_new("__mod_0__main", 1);
    g_wrapReg = 0;
}

static void finish_entry_wrapper(void) {
    g_cur = g_wrapIdx;
    g_nextreg = g_wrapReg;
    for (int i = g_nmod - 1; i >= 0; i--)         /* dependencies first */
        fn_push_instr(OP_CALL, 0, g_initIdx[i], 0, 3);
    fn_push_instr(OP_CALL, 0, g_mainIdx, 0, 3);   /* r0 = main()  */
    fn_push_instr(OP_HALT, 0, 0, 0, 0);
    g_fn[g_wrapIdx].localCount = g_nextreg > 0 ? g_nextreg : 1;
    g_entryIdx = g_wrapIdx;
}

static void skip_import_stmt(void) {
    advance();                                   /* from  */
    if (peek()->kind != T_STR) die("expected a quoted module path after 'from'");
    advance();
    if (!is_id("import")) die("expected 'import' after the module path");
    advance();
    for (;;) {
        if (peek()->kind != T_ID) die("expected a name to import");
        advance();
        if (is_punct(",")) { advance(); continue; }
        break;
    }
    if (is_punct(";")) advance();
}

static void gen_module(Module *m) {
    int emitted = 0;
    mod_enter(m);
    g_cur = m->initIdx;
    g_nextreg = g_initReg[m->idx];
    while (peek()->kind != T_EOF) {
        if (is_id("fn")) {
            advance();
            if (emitted >= m->nfns) die("internal: more functions than prescanned in %s", m->path);
            g_line = peek()->line;
            g_initReg[m->idx] = g_nextreg;      /* parse_function_body resets it */
            parse_function_body(m->fns[emitted].fnIdx);
            emitted++;
            g_cur = m->initIdx;
            g_nextreg = g_initReg[m->idx];
            continue;
        }

        if (is_id("from")) {
            g_line = peek()->line;
            skip_import_stmt();                 /* imports are compile-time only */
            continue;
        }
        if (is_id("import")) {
            g_line = peek()->line;
            die("write 'from \"./file.tll\" import name': a bare 'import' is not part of TLL-1");
        }

        /* top-level `let g = e`: the initialiser lands in this module's global
           segment and runs in this module's init thunk. */
        if (is_id("let")) {
            g_line = peek()->line;
            advance();
            char name[128];
            expect_id(name, sizeof(name));
            int gi = lookup_global_in(m->idx, name);
            if (gi < 0) die("internal: global '%s' was not prescanned", name);
            skip_type_annotation();
            expect_punct("=");
            int r = parse_expr();
            fn_push_instr(OP_STORE_GLOBAL, gi, r, 0, 2);   /* STORE_GLOBAL a=index b=src */
            if (is_punct(";")) advance();
            continue;
        }

        if (is_punct(";")) { advance(); continue; }
        die("top-level statement '%s' is outside TLL-1 (only fn definitions, from-import, and let g = e)",
            tok_desc(peek()));
    }
    /* Close the init thunk: a function that falls off its end would otherwise
       run straight into the next function's instructions. */
    {
        int idx = const_add(C_NULL, 0, NULL);
        int r = newreg();
        fn_push_instr(OP_LOAD_CONST, r, idx, 0, 2);
        fn_push_instr(OP_RET, r, 0, 0, 1);
    }
    g_initReg[m->idx] = g_nextreg;
    if (emitted != m->nfns) die("internal: function count mismatch in %s", m->path);
    mod_leave(m);
}

static void resolve_imports(void) {
    for (int i = 0; i < g_nmod; i++) {
        for (int k = 0; k < g_mod[i].nimps; k++) {
            int target = g_mod[i].imps[k].target;
            int line = g_mod[i].imps[k].line;
            for (int n = 0; n < g_mod[i].imps[k].nnames; n++) {
                const char *name = g_mod[i].imps[k].names[n];
                int fi, gi;
                g_file = g_mod[i].path;
                g_line = line;
                fi = fn_own(target, name);
                if (fi >= 0) { bind_add(i, name, 0, fi); continue; }
                gi = lookup_global_in(target, name);
                if (gi >= 0) { bind_add(i, name, 1, gi); continue; }
                die("module %s has no name '%s' to import", g_mod[target].path, name);
            }
        }
    }
}

static void generate(void) {
    create_thunks();
    for (int i = 0; i < g_nmod; i++) gen_module(&g_mod[i]);
    finish_entry_wrapper();
}

/* -------------------------------------------------------------- JSON output */


static void json_string(FILE *out, const char *s) {
    fputc('"', out);
    for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
        switch (*p) {
            case '"':  fputs("\\\"", out); break;
            case '\\': fputs("\\\\", out); break;
            case '\n': fputs("\\n", out); break;
            case '\r': fputs("\\r", out); break;
            case '\t': fputs("\\t", out); break;
            default:
                if (*p < 0x20) fprintf(out, "\\u%04X", *p);
                else fputc(*p, out);
        }
    }
    fputc('"', out);
}

static void write_bytecode(FILE *out) {
    int mainIdx = g_entryIdx;
    if (mainIdx < 0) die("internal: entry wrapper missing");

    fputs("{\"bytecodeVersion\":\"1.2\",", out);
    fprintf(out, "\"globalCount\":%d,", g_nglob);
    fprintf(out, "\"mainFunctionIndex\":%d,", mainIdx);

    fputs("\"constants\":[", out);
    for (int i = 0; i < g_nconst; i++) {
        if (i) fputc(',', out);
        switch (g_const[i].kind) {
            case C_INT:  fprintf(out, "%ld", g_const[i].ival); break;
            case C_BOOL: fputs(g_const[i].ival ? "true" : "false", out); break;
            case C_NULL: fputs("null", out); break;
            default:     json_string(out, g_const[i].sval); break;
        }
    }
    fputs("],\"functions\":[", out);

    for (int f = 0; f < g_nfn; f++) {
        Fn *fn = &g_fn[f];
        if (f) fputc(',', out);
        fputs("{\"name\":", out);
        json_string(out, fn->name);
        /* localCount covers parameters plus every let in the body; the seed
           never reuses a slot, so g_nvar at end of body is the exact count.
           It is recorded per function in slotcount below. */
        fprintf(out, ",\"paramCount\":%d,\"localCount\":%d,\"instructions\":[",
                fn->paramCount, fn->localCount);
        for (int i = 0; i < fn->len; i++) {
            if (i) fputc(',', out);
            fprintf(out, "{\"op\":%d,\"operands\":[", fn->code[i].op);
            for (int k = 0; k < fn->code[i].n; k++) {
                if (k) fputc(',', out);
                fprintf(out, "%d", fn->code[i].ops[k]);
            }
            fputs("]}", out);
        }
        fputs("]}", out);
    }
    fputs("]}\n", out);
}

/* -------------------------------------------------------------------- main */

static char *read_file(const char *path) {
    FILE *f = fopen(path, "rb");
    if (!f) { fprintf(stderr, "seedc: cannot open %s\n", path); exit(2); }
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    char *buf = (char *)xmalloc((size_t)n + 1);
    if (n > 0 && fread(buf, 1, (size_t)n, f) != (size_t)n) {
        fprintf(stderr, "seedc: short read on %s\n", path);
        exit(2);
    }
    buf[n] = 0;
    fclose(f);
    return buf;
}

int main(int argc, char **argv) {
    const char *in = NULL, *out = NULL;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "-o")) {
            if (i + 1 >= argc) { fprintf(stderr, "seedc: -o needs a path\n"); return 2; }
            out = argv[++i];
        } else if (!strcmp(argv[i], "--help") || !strcmp(argv[i], "-h")) {
            fprintf(stderr, "usage: seedc <input.tll> -o <output.tllbc>\n");
            return 0;
        } else if (!in) {
            in = argv[i];
        } else {
            fprintf(stderr, "seedc: unexpected argument %s\n", argv[i]);
            return 2;
        }
    }
    if (!in || !out) {
        fprintf(stderr, "usage: seedc <input.tll> -o <output.tllbc>\n");
        return 2;
    }

    /* Load the module graph first: numbering, identity and cycle detection all
       happen before any code is generated, because a function index and a global
       slot are only meaningful once every module is known (D-M1/D-M2). */
    {
        char entrypath[2048];
        int stack[128];
        int mi;
        path_norm("", in, entrypath, sizeof(entrypath));
        g_file = entrypath;
        g_line = 1;
        mi = mod_add(entrypath);
        mod_load(mi, stack, 0, entrypath, 1);
        if (mi != 0) die("internal: the entry file is not module 0");
    }
    for (int i = 0; i < g_nmod; i++) prescan_functions(&g_mod[i]);
    for (int i = 0; i < g_nmod; i++) prescan_globals(&g_mod[i]);
    resolve_imports();
    generate();

    g_file = in;

    /* localCount is finalised here: every function's slots were added while its
       body was generated, so record the per-function count now. */
    {
        /* recompute by walking each function's STORE_VAR operands (max slot +1)
           so a function that never stores still reports its parameter count. */
        for (int f = 0; f < g_nfn; f++) {
            Fn *fn = &g_fn[f];
            if (f == g_entryIdx) continue;      /* the entry thunk owns its slot */
            int maxslot = fn->paramCount;
            if (fn->localCount > maxslot) maxslot = fn->localCount;
            for (int i = 0; i < fn->len; i++)
                if ((fn->code[i].op == OP_STORE_VAR || fn->code[i].op == OP_BOX_LOCAL) &&
                    fn->code[i].ops[0] + 1 > maxslot)
                    maxslot = fn->code[i].ops[0] + 1;
            fn->localCount = maxslot;
        }
    }

    FILE *f = fopen(out, "wb");
    if (!f) { fprintf(stderr, "seedc: cannot write %s\n", out); return 2; }
    write_bytecode(f);
    fclose(f);

    fprintf(stderr, "seedc: %s -> %s (%d function%s, %d constant%s)\n",
            in, out, g_nfn, g_nfn == 1 ? "" : "s",
            g_nconst, g_nconst == 1 ? "" : "s");
    return 0;
}
