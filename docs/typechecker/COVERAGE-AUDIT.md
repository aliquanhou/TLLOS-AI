# Type Checker Coverage Audit — Day 1

**Baseline:** `main` at `9ea536d0bdf359eea9fe2c227297b5f027dfc45f`  
**Work branch:** `feature/typechecker-coverage-audit`  
**Host:** Windows x64, MinGW-w64 GCC 16.2.0  
**Scope:** observation only; no language semantics changed in this step.

## Verified baseline

- Native launcher build completed: `host/c/tllvm.exe` (size not recorded — PE header is non-deterministic, see `docs/templates/STATUS.md`).
- Two-stage bootstrap reached Stage 2 and produced `tools/TLLC/tllc.tllbc`.
- Kernel suite: **47/47 PASS** at this baseline; the suite has since grown to 50 cases — current number is in `README.md`.
- Scope semantics hard gate: **95/95 PASS**.
- Seed bootstrap reported **997 uninferable sites** while compiling its 421-statement bootstrap input.
- A second direct compile of the restored `compiler/compiler.tll` reported **1,084 uninferable sites**, zero type errors, and 438 statements. This is the more relevant current compiler-source baseline; neither count applies to every possible TLL program.

## Source inspection findings

Primary implementation: `compiler/typechecker.tll`.

1. `tc_unproven` is a single aggregate counter, reset in `check()` and exposed through `checkUnproven()`.
2. The counter is incremented in only three code paths:
   - arithmetic `+` when operand types are not known;
   - other arithmetic operators when operand types are not known;
   - builtin-module calls whose return type is absent from `builtinReturnTypeName`.
3. Several inference fallbacks are currently **not included** in that counter:
   - `Member` checks its object and returns `auto`;
   - `Index` checks object/index and returns `auto`;
   - `Pipe` checks both sides and returns `auto`;
   - general calls may return `auto` for standard-library or unresolved callable types.
4. `typeList()` and `typeMap()` carry only a name/kind pair. Array and map literal checking visits child expressions but does not retain element/key/value types. Index expressions therefore cannot recover a precise element/value type from these containers.
5. The current aggregate count is therefore **not a complete coverage metric**. Reducing it alone would not prove that the checker covers more expressions.

## First development decision

Do not tighten type errors yet. First make the blind spots measurable and regression-testable.

### Acceptance criteria for the next small change

- Every deliberate `auto` fallback in expression checking is classified.
- Each unproven site records a stable category and source line (when present).
- The summary distinguishes counted unknown arithmetic, unknown builtin returns, member access, indexing, pipe expressions, and unresolved/general calls.
- Existing 47 runtime tests and 95 scope assertions remain green.
- Add positive and negative typechecker fixtures before changing inference semantics.
- No READY claim, no suppression of warnings, and no main-branch merge without independent evidence.

## Out of scope for this audit

This document does not claim that all 997 sites are bugs. Some are legitimate dynamic or host-boundary values. The next step is to classify them, determine which can be inferred soundly, and leave genuinely dynamic values explicitly typed as such rather than silently treating them as statically verified.
