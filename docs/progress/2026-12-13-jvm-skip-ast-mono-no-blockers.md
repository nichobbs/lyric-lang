# 2026-12-13: the JVM builds every via-TIR fixture without the AST monomorphiser (D1396)

The two fixtures `scripts/ci/jvm-skip-ast-mono-e2e.sh` listed as blocked build with `LYRIC_JVM_SKIP_AST_MONO=1`:

- `morelower`: a module value that calls an instance of a generic `@externTarget` wrapper (`Std.EnvironmentHost.newConcurrentMap`) calls the generic's own erased wrapper (`hostInstanceCallee`).
- `structtostring_generic`: a typed-IR structural renderer (`__lyric_str_<type>`) is a demanded function of the calling unit, emitted like a closed instance (`isShowHelper`).

`KNOWN_BLOCKED` is empty and all 160 fixtures print what the default build prints. A module value whose initialiser the typed IR does not lower now says why in the `LYRIC_JVM_VIA_TIR_TRACE=1` census (`fallback val <name>: <reason>`). Remaining for #10007: the JVM self-test and ecosystem suites with the switch on, then making it the default and D1125.
