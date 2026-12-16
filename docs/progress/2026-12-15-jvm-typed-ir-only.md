# JVM: the typed IR is the only body lowering (docs/70 phase 4b part 23, D1438)

Step 2 of D1125. The item lowering no longer falls back to the AST lowering for a function, member or module value; one the typed IR does not lower is `J0010` (every census entry, no tolerated family). `LYRIC_JVM_VIA_TIR` and `LYRIC_JVM_TIR_STRICT` are removed, `--no-via-tir` is an error for `--target jvm` (it stays for `--target dotnet`), and the AST-versus-TIR script comparisons became specified-output checks (`jvm-skip-ast-mono-e2e.sh` and `jvm-census-diff.sh` are deleted; `lamrange` joined `jvm-via-tir-e2e.sh`). The AST expression lowering remains only for `wire` binding initialisers (Q-TIR-006).

`Jvm.Bridge.compileToJar`, the AST-only entry of the numbered self-tests `self_test_b130` to `self_test_b134`, now calls `compileToJarBundled`; left alone it emitted no function bodies (D1438).
