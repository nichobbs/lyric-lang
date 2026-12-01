# D932: scalar JVM functions are lowered from TIR behind `--via-tir` (docs/70 phase 4b, slice 1)

Status: accepted; shipped. Slice 1 of the plan of D930.

## Decision

1. **`Jvm.TirLower` (`lyric-compiler/jvm/tir_lower.l`)** lowers one `TFnDecl` to the `LFunc` the AST lowering would have produced. It imports `Lyric.Tir`, `Lyric.Symbols` and `Jvm.Lowering`, reads every type from `TExpr.ty` and every callee from the linkage table, and looks up no name. Slice 1 covers `Bool`, `Byte`-free scalar code over `Int`, `Long`, `Float`, `Double` and `Char`: parameters and results, locals and `var`s, literals, the arithmetic, comparison, bitwise and logic operators, widening conversions, `if` (as a statement and as a value), `match` on scalars (literals, ranges, bindings, guards, or-patterns without bindings), `while`, `loop`, `for` over an integer range, `break`, `continue`, `return`, assignment and compound assignment to locals, and direct calls of the unit's own functions. Everything else is a fallback with a reason: a `String`, a record, a generic function, an unsigned or `Byte` operation, a call into another package, a contract, an `async` function.

2. **The seam is `tirOrAstFunc` in `Jvm.Codegen`.** The AST lowering always runs; `Jvm.TirLower.tirTryFunction` then looks the function up in the package's TIR by DefPath key (`Pkg::name(P1,P2)`), lowers it, and replaces the AST `LFunc` only when the descriptors agree. A function whose name two functions share (an overload) or a dot-named function (a derive, a method) has no TIR lookup and stays on the AST path. The linkage table (`TirLowerEnv.callees`) is built once per package from the code generator's own signature registry, so a TIR-lowered function and an AST-lowered one call each other through one ABI.

3. **The switch is `--via-tir` / `--no-via-tir` on `lyric build --target jvm`** (`LYRIC_JVM_VIA_TIR=1`/`0`), off by default in this slice. With it on, the build asks the middle end for the user package's TIR (`MiddleEndOptions.wantTir`) and prints `jvm via-TIR: N of M functions lowered from TIR` and one `  fallback: <reason> x <count>` line per reason, most frequent first, on stderr, like native. Only the user package is lowered from TIR in this slice; sibling and bundled packages stay on the AST path.

4. **Arithmetic mirrors the AST path, not the language reference.** The JVM AST path wraps `Int` and `Long` arithmetic and divides with `idiv`/`ldiv` (a zero divisor throws); slice 1 emits the same instructions so the two paths cannot disagree. Closing the difference with docs/01 (checked arithmetic, D163) is a change of both lowerings and lands with the deletion of the AST path.

## Verification

`scripts/ci/jvm-via-tir-e2e.sh` builds `scripts/ci/jvm-via-tir/scalars.l` with and without `--via-tir`, runs both under `java`, requires identical output and the exact output the program is specified to print, and requires the expected census (every function but `main`, which prints through `Console.println` and waits for the strings slice).
