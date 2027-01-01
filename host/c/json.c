/* Minimal JSON parser for loading .tllbc bytecode files */
#include "tllvm.h"
#include <ctype.h>

static void skip_ws(const char **p) {
    while (**p && isspace((unsigned char)**p)) (*p)++;
}

/* Malformed input must degrade to "not JSON", never to a crash: this parser is
   reachable from an HTTP request body, so a client controls the bytes. */
static int g_json_failed = 0;
static int g_json_depth = 0;
#define JSON_MAX_DEPTH 128

static TLLValue parse_json_value(const char **p);

static char *parse_json_string(const char **p) {
    if (**p != '"') { g_json_failed = 1; return NULL; }
    (*p)++;
    int cap = 64, len = 0;
    char *buf = (char*)malloc(cap);
    while (**p && **p != '"') {
        if (**p == '\\') {
            (*p)++;
            char c = **p;
            switch (c) {
                case 'n': c = '\n'; break;
                case 't': c = '\t'; break;
                case 'r': c = '\r'; break;
                case '\\': c = '\\'; break;
                case '"': c = '"'; break;
                case '/': c = '/'; break;
                case 'u': {
                    /* TLL-025: parse \uXXXX and encode as UTF-8 */
                    unsigned int cp = 0;
                    int valid = 1;
                    for (int h = 0; h < 4; h++) {
                        char hc = (*p)[h];
                        unsigned int hv;
                        if (hc >= '0' && hc <= '9') hv = hc - '0';
                        else if (hc >= 'a' && hc <= 'f') hv = hc - 'a' + 10;
                        else if (hc >= 'A' && hc <= 'F') hv = hc - 'A' + 10;
                        else { valid = 0; break; }
                        cp = (cp << 4) | hv;
                    }
                    (*p) += 4;
                    if (!valid || cp == 0) { c = '?'; break; }
                    if (cp < 0x80) {
                        c = (char)cp;
                    } else if (cp < 0x800) {
                        if (len + 2 >= cap) { cap *= 2; buf = (char*)realloc(buf, cap); }
                        buf[len++] = (char)(0xC0 | (cp >> 6));
                        c = (char)(0x80 | (cp & 0x3F));
                    } else {
                        if (len + 3 >= cap) { cap *= 2; buf = (char*)realloc(buf, cap); }
                        buf[len++] = (char)(0xE0 | (cp >> 12));
                        buf[len++] = (char)(0x80 | ((cp >> 6) & 0x3F));
                        c = (char)(0x80 | (cp & 0x3F));
                    }
                    break;
                }
                default: break;
            }
            if (len + 1 >= cap) { cap *= 2; buf = (char*)realloc(buf, cap); }
            buf[len++] = c;
        } else {
            if (len + 1 >= cap) { cap *= 2; buf = (char*)realloc(buf, cap); }
            buf[len++] = **p;
        }
        (*p)++;
    }
    if (**p == '"') {
        (*p)++;
    } else {
        g_json_failed = 1; /* unterminated string */
    }
    buf[len] = '\0';
    return buf;
}

static TLLValue parse_json_number(const char **p) {
    char *start = (char*)*p;
    int is_float = 0;
    if (**p == '-') (*p)++;
    while (isdigit((unsigned char)**p)) (*p)++;
    if (**p == '.') { is_float = 1; (*p)++; while (isdigit((unsigned char)**p)) (*p)++; }
    if (**p == 'e' || **p == 'E') {
        is_float = 1; (*p)++;
        if (**p == '+' || **p == '-') (*p)++;
        while (isdigit((unsigned char)**p)) (*p)++;
    }
    int len = (int)(*p - start);
    char *numstr = (char*)malloc(len + 1);
    memcpy(numstr, start, len);
    numstr[len] = '\0';
    TLLValue v;
    if (is_float) {
        v = tll_float(atof(numstr));
    } else {
        v = tll_int(atoll(numstr));
    }
    free(numstr);
    return v;
}

static TLLValue parse_json_array(const char **p) {
    (*p)++; /* skip [ */
    TLLValue arr = tll_array();
    skip_ws(p);
    if (**p == ']') { (*p)++; return arr; }
    if (++g_json_depth > JSON_MAX_DEPTH) { g_json_failed = 1; g_json_depth--; return arr; }
    while (1) {
        skip_ws(p);
        TLLValue v = parse_json_value(p);
        array_push(arr.as.array, v);
        skip_ws(p);
        if (**p == ',') { (*p)++; continue; }
        if (**p == ']') { (*p)++; break; }
        g_json_failed = 1;
        break;
    }
    g_json_depth--;
    return arr;
}

static TLLValue parse_json_object(const char **p) {
    (*p)++; /* skip { */
    TLLValue map = tll_map();
    skip_ws(p);
    if (**p == '}') { (*p)++; return map; }
    if (++g_json_depth > JSON_MAX_DEPTH) { g_json_failed = 1; g_json_depth--; return map; }
    while (1) {
        skip_ws(p);
        char *key = parse_json_string(p);
        if (!key) { g_json_failed = 1; break; }
        skip_ws(p);
        if (**p != ':') { g_json_failed = 1; free(key); break; }
        (*p)++;
        skip_ws(p);
        TLLValue v = parse_json_value(p);
        map_set(map.as.map, key, v);
        free(key);
        skip_ws(p);
        if (**p == ',') { (*p)++; continue; }
        if (**p == '}') { (*p)++; break; }
        g_json_failed = 1;
        break;
    }
    g_json_depth--;
    return map;
}

static TLLValue parse_json_value(const char **p) {
    skip_ws(p);
    char c = **p;
    if (c == '"') {
        char *s = parse_json_string(p);
        if (!s) return tll_null();
        TLLValue v = tll_string(s);
        free(s);
        return v;
    }
    if (c == '{') return parse_json_object(p);
    if (c == '[') return parse_json_array(p);
    if (c == '-' || isdigit((unsigned char)c)) return parse_json_number(p);
    if (strncmp(*p, "true", 4) == 0) { *p += 4; return tll_bool(1); }
    if (strncmp(*p, "false", 5) == 0) { *p += 5; return tll_bool(0); }
    if (strncmp(*p, "null", 4) == 0) { *p += 4; return tll_null(); }
    g_json_failed = 1;
    return tll_null();
}

TLLValue tll_parse_json(const char **json) {
    g_json_failed = 0;
    g_json_depth = 0;
    TLLValue v = parse_json_value(json);
    skip_ws(json);
    if (**json != '\0') g_json_failed = 1;
    if (g_json_failed) {
        tll_value_free(v);
        return tll_null();
    }
    return v;
}

static TLLInstruction *parse_instructions(TLLValue arr, int *count) {
    if (arr.type != TLL_ARRAY) { *count = 0; return NULL; }
    int n = arr.as.array->length;
    TLLInstruction *instrs = (TLLInstruction*)calloc(n, sizeof(TLLInstruction));
    for (int i = 0; i < n; i++) {
        TLLValue obj = arr.as.array->items[i];
        if (obj.type != TLL_MAP) continue;
        TLLValue opv = map_get(obj.as.map, "op");
        instrs[i].op = (opv.type == TLL_INT) ? (int)opv.as.integer : 0;
        TLLValue opsv = map_get(obj.as.map, "operands");
        if (opsv.type == TLL_ARRAY) {
            int oc = opsv.as.array->length;
            instrs[i].operandCount = oc;
            instrs[i].operands = (int*)calloc(oc, sizeof(int));
            for (int j = 0; j < oc; j++) {
                TLLValue ov = opsv.as.array->items[j];
                if (ov.type == TLL_INT) instrs[i].operands[j] = (int)ov.as.integer;
                else if (ov.type == TLL_FLOAT) instrs[i].operands[j] = (int)ov.as.floating;
            }
        } else {
            instrs[i].operandCount = 0;
            instrs[i].operands = NULL;
        }
    }
    *count = n;
    return instrs;
}

TLLProgram *tll_load_program(const char *filename) {
    FILE *f = fopen(filename, "rb");
    if (!f) { fprintf(stderr, "tllvm: cannot open %s\n", filename); return NULL; }
    fseek(f, 0, SEEK_END);
    long size = ftell(f);
    fseek(f, 0, SEEK_SET);
    char *data = (char*)malloc(size + 1);
    fread(data, 1, size, f);
    data[size] = '\0';
    fclose(f);

    const char *p = data;
    TLLValue root = parse_json_value(&p);
    if (root.type != TLL_MAP) {
        fprintf(stderr, "tllvm: invalid bytecode format\n");
        free(data);
        return NULL;
    }

    /* Bytecode container version negotiation (docs/spec/RELEASE-SPEC.md §4;
       this comment used to cite spec/BYTECODE.md, a file that never existed).
     * - field absent            -> a pre-1.2 artifact, treated as 1.1, accepted
     * - major > engine major    -> refuse: the engine cannot know the semantics
     * - major == engine major   -> accept (the format is append-only)
     * A missing field is not an error because 1.1 containers predate the field. */
    TLLValue bv = map_get(root.as.map, "bytecodeVersion");
    if (bv.type == TLL_STRING) {
        int bMajor = atoi(bv.as.string);
        int bMinor = 0;
        const char *dot = strchr(bv.as.string, '.');
        if (dot) bMinor = atoi(dot + 1);
        if (bMajor > TLL_BYTECODE_MAJOR) {
            fprintf(stderr,
                    "tllvm: bytecode version %s is newer than this engine (%d.%d); upgrade the engine\n",
                    bv.as.string, TLL_BYTECODE_MAJOR, TLL_BYTECODE_MINOR);
            free(data);
            return NULL;
        }
        if (bMajor == TLL_BYTECODE_MAJOR && bMinor > TLL_BYTECODE_MINOR) {
            fprintf(stderr,
                    "tllvm: warning: bytecode version %s is newer than this engine (%d.%d); "
                    "reading it on a best-effort basis\n",
                    bv.as.string, TLL_BYTECODE_MAJOR, TLL_BYTECODE_MINOR);
        }
    } else if (bv.type != TLL_NULL && bv.type != TLL_MAP /* map_get miss returns null */) {
        fprintf(stderr, "tllvm: invalid bytecode format: bytecodeVersion must be a string\n");
        free(data);
        return NULL;
    }

    TLLProgram *prog = (TLLProgram*)calloc(1, sizeof(TLLProgram));

    /* Parse functions */
    TLLValue funcs = map_get(root.as.map, "functions");
    if (funcs.type == TLL_ARRAY) {
        prog->functionCount = funcs.as.array->length;
        prog->functions = (TLLFunction*)calloc(prog->functionCount, sizeof(TLLFunction));
        for (int i = 0; i < prog->functionCount; i++) {
            TLLValue fobj = funcs.as.array->items[i];
            if (fobj.type != TLL_MAP) continue;
            TLLValue name = map_get(fobj.as.map, "name");
            prog->functions[i].name = (name.type == TLL_STRING) ? strdup(name.as.string) : strdup("?");
            TLLValue pc = map_get(fobj.as.map, "paramCount");
            prog->functions[i].paramCount = (pc.type == TLL_INT) ? (int)pc.as.integer : 0;
            TLLValue lc = map_get(fobj.as.map, "localCount");
            prog->functions[i].localCount = (lc.type == TLL_INT) ? (int)lc.as.integer : 0;
            TLLValue instrs = map_get(fobj.as.map, "instructions");
            prog->functions[i].instructions = parse_instructions(instrs, &prog->functions[i].instructionCount);
        }
    }

    /* Compute maxRegister for each function (P0-10: avoid scanning all 4096 regs) */
    for (int i = 0; i < prog->functionCount; i++) {
        int maxR = 0;
        TLLFunction *fn = &prog->functions[i];
        for (int j = 0; j < fn->instructionCount; j++) {
            TLLInstruction *inst = &fn->instructions[j];
            for (int k = 0; k < inst->operandCount; k++) {
                if (inst->operands[k] > maxR && inst->operands[k] < 4096) {
                    maxR = inst->operands[k];
                }
            }
        }
        fn->maxRegister = maxR + 1;  /* +1 because we need count, not max index */
        if (fn->maxRegister < 1) fn->maxRegister = 1;
    }

    /* Parse constants */
    TLLValue consts = map_get(root.as.map, "constants");
    if (consts.type == TLL_ARRAY) {
        prog->constantCount = consts.as.array->length;
        prog->constants = (TLLValue*)calloc(prog->constantCount, sizeof(TLLValue));
        for (int i = 0; i < prog->constantCount; i++) {
            TLLValue v = consts.as.array->items[i];
            /* Detect function value objects: {"__fn":true, "fnIdx":N, "env":...} */
            if (v.type == TLL_MAP) {
                TLLValue fnFlag = map_get(v.as.map, "__fn");
                if (fnFlag.type == TLL_BOOL && fnFlag.as.boolean) {
                    TLLValue idxVal = map_get(v.as.map, "fnIdx");
                    int fnIdx = (idxVal.type == TLL_INT) ? (int)idxVal.as.integer : 0;
                    TLLValue envVal = map_get(v.as.map, "env");
                    TLLClosureEnv *env = NULL;
                    if (envVal.type != TLL_NULL) {
                        /* Closure with environment - for now create empty env */
                        env = (TLLClosureEnv*)calloc(1, sizeof(TLLClosureEnv));
                        env->capacity = 1;
                        env->upvalues = (TLLUpvalue**)calloc(1, sizeof(TLLUpvalue*));
                    }
                    prog->constants[i] = tll_function(fnIdx, env);
                    continue;
                }
                /* Detect builtin value objects: {"__builtin":true, "idx":N} */
                TLLValue builtinFlag = map_get(v.as.map, "__builtin");
                if (builtinFlag.type == TLL_BOOL && builtinFlag.as.boolean) {
                    TLLValue idxVal = map_get(v.as.map, "idx");
                    int idx = (idxVal.type == TLL_INT) ? (int)idxVal.as.integer : 0;
                    prog->constants[i] = tll_builtin(idx);
                    continue;
                }
            }
            tll_value_incref(v);
            prog->constants[i] = v;
        }
    }

    TLLValue mfi = map_get(root.as.map, "mainFunctionIndex");
    prog->mainFunctionIndex = (mfi.type == TLL_INT) ? (int)mfi.as.integer : 0;
    TLLValue gc = map_get(root.as.map, "globalCount");
    prog->globalCount = (gc.type == TLL_INT) ? (int)gc.as.integer : 0;

    /* v2 source map: source file table + per-function position entries.
     * Both fields are optional; bytecode without them behaves as before. */
    TLLValue srcs = map_get(root.as.map, "sources");
    if (srcs.type == TLL_ARRAY) {
        prog->sourceCount = srcs.as.array->length;
        prog->sources = (char**)calloc(prog->sourceCount, sizeof(char*));
        for (int i = 0; i < prog->sourceCount; i++) {
            TLLValue s = srcs.as.array->items[i];
            prog->sources[i] = (s.type == TLL_STRING) ? strdup(s.as.string) : strdup("");
        }
    }

    TLLValue maps = map_get(root.as.map, "maps");
    if (maps.type == TLL_ARRAY) {
        int fnCount = maps.as.array->length;
        if (fnCount > prog->functionCount) fnCount = prog->functionCount;
        for (int i = 0; i < fnCount; i++) {
            TLLValue m = maps.as.array->items[i];
            if (m.type != TLL_ARRAY || m.as.array->length == 0) continue;
            int cap = m.as.array->length;
            TLLFunction *fn = &prog->functions[i];
            int *pc = (int*)calloc(cap, sizeof(int));
            int *sid = (int*)calloc(cap, sizeof(int));
            int *ln = (int*)calloc(cap, sizeof(int));
            int *co = (int*)calloc(cap, sizeof(int));
            int cnt = 0;
            for (int j = 0; j < cap; j++) {
                TLLValue e = m.as.array->items[j];
                if (e.type != TLL_ARRAY || e.as.array->length < 4) continue;
                TLLValue vpc = e.as.array->items[0];
                TLLValue vsid = e.as.array->items[1];
                TLLValue vln = e.as.array->items[2];
                TLLValue vco = e.as.array->items[3];
                if (vpc.type != TLL_INT || vsid.type != TLL_INT ||
                    vln.type != TLL_INT || vco.type != TLL_INT) continue;
                pc[cnt] = (int)vpc.as.integer;
                sid[cnt] = (int)vsid.as.integer;
                ln[cnt] = (int)vln.as.integer;
                co[cnt] = (int)vco.as.integer;
                cnt++;
            }
            if (cnt == 0) {
                free(pc); free(sid); free(ln); free(co);
                continue;
            }
            fn->mapPc = pc;
            fn->mapSrc = sid;
            fn->mapLine = ln;
            fn->mapCol = co;
            fn->mapCount = cnt;
        }
    }

    free(data);
    /* Note: root value and its children are intentionally not freed - constants array references them */
    return prog;
}
