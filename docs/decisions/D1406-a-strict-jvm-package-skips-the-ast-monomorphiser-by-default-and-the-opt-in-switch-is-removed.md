# D1406: a strict JVM package skips the AST monomorphiser by default and the opt-in switch is removed (docs/70 phase 4b part 21)

**Status:** accepted; implemented. Completes D1395's removal condition (#10007); the JVM twin of D1383 (MSIL).

`LYRIC_JVM_SKIP_AST_MONO` is gone. A JVM package skips the AST monomorphiser when it is strict (`pipeSkipsAstMono(label, viaTirRequested and strictTirRequested)`: the default; `LYRIC_JVM_TIR_STRICT=0` and `--no-via-tir` turn strict mode and the skip off), so `Lyric.Tir.Mono` makes every instance and the JVM lowers it from the typed IR.

The conditions of #10007 were met by D1396 (every via-TIR fixture builds without the AST copy), D1397 and D1398 (the JVM generics batch and, with the by-reference instances of #10036, every file of it passes with the switch on; the ecosystem suites pass) and the `compiler-self-tests-jvm*` steps, run with the switch on before the flip.

`scripts/ci/jvm-skip-ast-mono-e2e.sh` no longer sets a switch: it builds every fixture of `scripts/ci/jvm-via-tir/` by default and with `LYRIC_JVM_TIR_STRICT=0` (the AST monomorphiser kept) and requires the same stdout. The six fixtures D1397 and D1398 added are ordinary `check_fixture` entries of `scripts/ci/jvm-via-tir-e2e.sh`.

## Not decided

Deleting the AST body lowering and its inference (D1125).
