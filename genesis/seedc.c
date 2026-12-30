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
 * Language accepted: TLL-0, the deliberately small bootstrap subset described
 * in genesis/LADDER.md. Anything outside TLL-0 is a hard error with a line
 * number - the seed never guesses.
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
            if (*p == '.') die("float literals are outside TLL-0");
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
    OP_HALT = 32
};

/* ---------------------------------------------------------------- codegen  */

typedef struct {
    int op;
    int ops[4];
    int n;
} Instr;

typedef struct {
    char *name;
    int paramCount;
    int localCount;
    Instr *code;
    int len, cap;
} Fn;

static Fn   *g_fn = NULL;
static int   g_nfn = 0, g_fncap = 0;
static int   g_cur = -1;        /* function being generated */
static int   g_nextreg = 0;     /* monotonic: no register is ever reused     */
static int   g_loopseq = 0;     /* synthesised loop locals must not collide  */

typedef struct { char *name; int slot; } Var;
static Var *g_var = NULL;
static int  g_nvar = 0, g_varcap = 0;

static Fn *cur(void) { return &g_fn[g_cur]; }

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

static int  newreg(void) {
    if (g_nextreg >= 4000) die("register pressure above 4000 in %s", cur()->name);
    return g_nextreg++;
}

static void add_var(const char *name, int slot) {
    if (g_nvar == g_varcap) {
        g_varcap = g_varcap ? g_varcap * 2 : 16;
        g_var = (Var *)xrealloc(g_var, (size_t)g_varcap * sizeof(Var));
    }
    g_var[g_nvar].name = xstrdup(name);
    g_var[g_nvar].slot = slot;
    g_nvar++;
}

static int find_var(const char *name) {
    for (int i = g_nvar - 1; i >= 0; i--)
        if (strcmp(g_var[i].name, name) == 0) return g_var[i].slot;
    return -1;
}

/* ------------------------------------------------------------ global table */

/* A top-level `let g = e` owns a global slot, not a local one. Globals are
   numbered in declaration order, which is also the order the entry thunk
   initialises them in, so a global is readable from any function but carries
   null until its initialiser has run. */
typedef struct { char *name; } Global;
static Global *g_glob = NULL;
static int  g_nglob = 0, g_globcap = 0;

static int add_global(const char *name) {
    if (g_nglob == g_globcap) {
        g_globcap = g_globcap ? g_globcap * 2 : 8;
        g_glob = (Global *)xrealloc(g_glob, (size_t)g_globcap * sizeof(Global));
    }
    g_glob[g_nglob].name = xstrdup(name);
    return g_nglob++;
}

static int lookup_global(const char *name) {
    for (int i = 0; i < g_nglob; i++)
        if (strcmp(g_glob[i].name, name) == 0) return i;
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

static int lookup_fn(const char *name) {
    for (int i = 0; i < g_nfn; i++)
        if (strcmp(g_fn[i].name, name) == 0) return i;
    return -1;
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
            if (!is_punct("(")) die("%s.%s used as a value is outside TLL-0", name, prop);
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
            die("builtin %s.%s is outside TLL-0", name, prop);
        }

        if (is_punct("(")) {
            int idx = lookup_fn(name);
            if (idx < 0) die("call to undefined function '%s'", name);
            return gen_call_args_and_emit(idx);
        }

        int slot = find_var(name);
        if (slot >= 0) {
            int r = newreg();
            fn_push_instr(OP_LOAD_VAR, r, slot, 0, 2);
            return r;
        }
        /* R-61: no local of that name -> try the global table before giving up. */
        int gi = lookup_global(name);
        if (gi >= 0) {
            int r = newreg();
            fn_push_instr(OP_LOAD_GLOBAL, r, gi, 0, 2);   /* LOAD_GLOBAL a=dst b=index */
            return r;
        }
        die("undefined variable '%s' (no local and no top-level let of that name)", name);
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
        int slot = g_nvar;          /* locals are numbered in declaration order */
        add_var(name, slot);
        fn_push_instr(OP_STORE_VAR, slot, r, 0, 2);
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
        int elemSlot = g_nvar;
        add_var(var, elemSlot);
        char ctr[64];
        snprintf(ctr, sizeof(ctr), "$for%d", g_loopseq++);
        int ctrSlot = g_nvar;
        add_var(ctr, ctrSlot);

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
        return;
    }
    if (is_id("fn")) die("nested functions are outside TLL-0");
    if (is_id("from") || is_id("import")) die("imports are outside TLL-0 (single-module programs only)");

    /* indexed assignment:  name[i] = value */
    if (peek()->kind == T_ID && peek_at(1)->kind == T_PUNCT &&
        !strcmp(peek_at(1)->text, "[") && index_assign_ahead()) {
        char name[128];
        snprintf(name, sizeof(name), "%s", peek()->text);
        int slot = find_var(name);
        if (slot < 0) die("assignment to undefined variable '%s'", name);
        advance();                                  /* name */
        advance();                                  /* [    */
        int idxr = parse_expr();
        expect_punct("]");
        expect_punct("=");
        int val = parse_expr();
        int obj = newreg();
        fn_push_instr(OP_LOAD_VAR, obj, slot, 0, 2);
        fn_push_instr(OP_INDEX_SET, obj, idxr, val, 3);   /* INDEX_SET a=obj b=idx c=value */
        if (is_punct(";")) advance();
        return;
    }

    /* assignment to an existing local:  name = expr */
    if (peek()->kind == T_ID && peek_at(1)->kind == T_PUNCT && !strcmp(peek_at(1)->text, "=")) {
        char name[128];
        snprintf(name, sizeof(name), "%s", peek()->text);
        int slot = find_var(name);
        int gi = (slot < 0) ? lookup_global(name) : -1;
        if (slot < 0 && gi < 0) die("assignment to undefined variable '%s'", name);
        advance(); advance();
        int r = parse_expr();
        if (slot >= 0) fn_push_instr(OP_STORE_VAR, slot, r, 0, 2);
        else fn_push_instr(OP_STORE_GLOBAL, gi, r, 0, 2);  /* STORE_GLOBAL a=index b=src */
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
    expect_punct("{");
    while (!is_punct("}")) {
        if (peek()->kind == T_EOF) die("unterminated block");
        g_line = peek()->line;
        parse_stmt();
    }
    expect_punct("}");
    g_nvar = savedVars;
}

static void parse_function_body(int fnIdx) {
    g_cur = fnIdx;
    g_nextreg = 0;
    g_nvar = 0;

    char name[128];
    expect_id(name, sizeof(name));

    expect_punct("(");
    int params = 0;
    if (!is_punct(")")) {
        for (;;) {
            char pname[128];
            expect_id(pname, sizeof(pname));
            skip_type_annotation();
            add_var(pname, params);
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
    parse_block();

    /* a function that falls off the end returns null, never garbage */
    Fn *f = &g_fn[fnIdx];
    if (f->len == 0 || f->code[f->len - 1].op != OP_RET) {
        int idx = const_add(C_NULL, 0, NULL);
        int r = newreg();
        fn_push_instr(OP_LOAD_CONST, r, idx, 0, 2);
        fn_push_instr(OP_RET, r, 0, 0, 1);
    }
    /* localCount must cover every local slot actually used */
    f->paramCount = f->paramCount;   /* recorded above */
}

/* --------------------------------------------------------------- top level */

static void prescan_functions(void) {
    int depth = 0;
    for (int i = 0; i < g_ntok; i++) {
        Tok *t = &g_tok[i];
        if (t->kind == T_PUNCT) {
            if (!strcmp(t->text, "{")) depth++;
            else if (!strcmp(t->text, "}")) depth--;
            continue;
        }
        if (depth != 0 || t->kind != T_ID || strcmp(t->text, "fn") != 0) continue;

        /* fn NAME ( params... ) */
        int j = i + 1;
        if (g_tok[j].kind != T_ID) die("expected a function name after 'fn'");
        char name[128];
        snprintf(name, sizeof(name), "%s", g_tok[j].text);
        if (lookup_fn(name) >= 0) die("function '%s' defined twice", name);
        j++;
        if (g_tok[j].kind != T_PUNCT || strcmp(g_tok[j].text, "(") != 0)
            die("expected '(' after function name '%s'", name);
        j++;
        int params = 0;
        int expect_param = 1;
        while (g_tok[j].kind != T_EOF) {
            if (g_tok[j].kind == T_PUNCT && !strcmp(g_tok[j].text, ")")) break;
            if (g_tok[j].kind == T_PUNCT && !strcmp(g_tok[j].text, ",")) { expect_param = 1; j++; continue; }
            if (g_tok[j].kind == T_PUNCT && !strcmp(g_tok[j].text, ":")) { j++; j++; continue; }
            if (expect_param) { params++; expect_param = 0; }
            j++;
        }
        /* R-01: the return type is not optional. `fn main() {` is a gap, not sugar. */
        if (!(g_tok[j].kind == T_PUNCT && !strcmp(g_tok[j].text, ")")))
            die("expected ')' after the parameters of '%s'", name);
        j++;
        if (!(g_tok[j].kind == T_PUNCT && !strcmp(g_tok[j].text, "->")))
            die("function '%s' must declare '-> <type>' (the return type is required)", name);
        j++;
        if (g_tok[j].kind != T_ID) die("expected a return type after '->' in '%s'", name);
        j++;
        if (!(g_tok[j].kind == T_PUNCT && !strcmp(g_tok[j].text, "{")))
            die("expected '{' after the return type of '%s'", name);
        if (g_nfn == g_fncap) {
            g_fncap = g_fncap ? g_fncap * 2 : 16;
            g_fn = (Fn *)xrealloc(g_fn, (size_t)g_fncap * sizeof(Fn));
        }
        memset(&g_fn[g_nfn], 0, sizeof(Fn));
        g_fn[g_nfn].name = xstrdup(name);
        g_fn[g_nfn].paramCount = params;
        g_nfn++;
    }
}

static void prescan_globals(void) {
    int depth = 0;
    for (int i = 0; i < g_ntok; i++) {
        Tok *t = &g_tok[i];
        if (t->kind == T_PUNCT) {
            if (!strcmp(t->text, "{")) depth++;
            else if (!strcmp(t->text, "}")) depth--;
            continue;
        }
        if (depth != 0 || t->kind != T_ID || strcmp(t->text, "let") != 0) continue;
        if (g_tok[i + 1].kind != T_ID) continue;                 /* not a declaration */
        if (!(g_tok[i + 2].kind == T_PUNCT && !strcmp(g_tok[i + 2].text, "=")))
            die("top-level let '%s' must be initialised (TLL-0 has no uninitialised globals)",
                g_tok[i + 1].text);
        if (lookup_global(g_tok[i + 1].text) >= 0)
            die("global '%s' declared twice", g_tok[i + 1].text);
        add_global(g_tok[i + 1].text);
    }
}

/* The entry thunk is created before the bodies so that top-level `let`
   initialisers can be emitted straight into it while the program is walked
   once, front to back. CALL main + HALT are appended at the end. */
static int g_wrapIdx = -1, g_wrapReg = 0, g_mainIdx = -1, g_entryIdx = -1;

static void begin_entry_wrapper(void) {
    g_mainIdx = lookup_fn("main");
    if (g_mainIdx < 0) die("this program has no fn main() - TLL-0 requires one");
    if (g_nfn == g_fncap) {
        g_fncap = g_fncap ? g_fncap * 2 : 16;
        g_fn = (Fn *)xrealloc(g_fn, (size_t)g_fncap * sizeof(Fn));
    }
    memset(&g_fn[g_nfn], 0, sizeof(Fn));
    g_fn[g_nfn].name = xstrdup("__mod_0__main");
    g_fn[g_nfn].paramCount = 0;
    g_fn[g_nfn].localCount = 1;
    g_wrapIdx = g_nfn++;
    g_wrapReg = 0;
}

static void finish_entry_wrapper(void) {
    g_cur = g_wrapIdx;
    g_nextreg = g_wrapReg;
    fn_push_instr(OP_CALL, 0, g_mainIdx, 0, 3);   /* r0 = main()  */
    fn_push_instr(OP_HALT, 0, 0, 0, 0);
    g_fn[g_wrapIdx].localCount = g_nextreg > 0 ? g_nextreg : 1;
    g_entryIdx = g_wrapIdx;
}

static void generate(void) {
    g_pos = 0;
    int emitted = 0;
    begin_entry_wrapper();
    while (peek()->kind != T_EOF) {
        if (is_id("fn")) {
            advance();
            if (emitted >= g_nfn) die("internal: more functions than prescanned");
            int idx = emitted;          /* declaration order == prescan order */
            g_line = peek()->line;
            parse_function_body(idx);
            emitted++;
            continue;
        }

        /* top-level `let g = e`: the initialiser runs in the entry thunk before
           main is called, and lands in a global slot (not a local). */
        if (is_id("let")) {
            g_line = peek()->line;
            g_cur = g_wrapIdx;
            g_nextreg = g_wrapReg;
            advance();
            char name[128];
            expect_id(name, sizeof(name));
            int gi = lookup_global(name);
            if (gi < 0) die("internal: global '%s' was not prescanned", name);
            skip_type_annotation();
            expect_punct("=");
            int r = parse_expr();
            fn_push_instr(OP_STORE_GLOBAL, gi, r, 0, 2);   /* STORE_GLOBAL a=index b=src */
            if (is_punct(";")) advance();
            g_wrapReg = g_nextreg;
            continue;
        }

        if (is_punct(";")) { advance(); continue; }
        die("top-level statement '%s' is outside TLL-0 (only fn definitions and let g = e)",
            tok_desc(peek()));
    }
    if (emitted != g_nfn - 1) die("internal: function count mismatch");
    if (g_nfn - 1 == 0) die("no functions in this program");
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

    g_file = in;
    char *src = read_file(in);
    tokenize(src);
    prescan_functions();
    prescan_globals();
    generate();

    /* localCount is finalised here: every function's slots were added while its
       body was generated, so record the per-function count now. */
    {
        /* recompute by walking each function's STORE_VAR operands (max slot +1)
           so a function that never stores still reports its parameter count. */
        for (int f = 0; f < g_nfn; f++) {
            Fn *fn = &g_fn[f];
            if (f == g_entryIdx) continue;      /* the entry thunk owns its slot */
            int maxslot = fn->paramCount;
            for (int i = 0; i < fn->len; i++)
                if (fn->code[i].op == OP_STORE_VAR && fn->code[i].ops[0] + 1 > maxslot)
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
