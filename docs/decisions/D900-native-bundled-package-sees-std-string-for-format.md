# D900 - A bundled standard library package that calls `formatN` sees `Std.String` when its TIR is built

**Status:** accepted, implemented in `Lyric.LlvmBridge` (`bundledTirOf`; docs/70 phase 3c, §12.2; completes D885)

## Decision

1. **`bundledTirOf` adds `Std.String` and its import closure to the packages a bundled package is checked against when the file calls `format1`-`format4`.** D885 builds `formatN(template, a1..aN)` as a call of `Std.String.formatArgs` when the builder can find that function, as the AST pipeline rewrites it. The AST pipeline links `Std.String` into any build whose sources use a format built-in (`pipeUsesFormatBuiltin`) without the package importing it; a bundled package's import closure did not include it, so the builder kept the `format2` built-in, and the native lowering reported `builtin format2 with 3 arguments` and left the function on the AST path. The package is checked against what it imports plus `Std.String` and what `Std.String` imports, only when it calls a format built-in and does not import it.
2. **`native-via-tir-census.sh` fails when a `fallback: builtin format` line appears** in the compiler-importing suites, so the gap cannot return unseen.

## Effect

The probe package of `llvm_stdlib_self_test.l` ("formatN inside a bundled Std package") lowers all of its functions from TIR (12 of 13 became 13 of 13).
