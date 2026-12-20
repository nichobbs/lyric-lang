# The typed IR is the MSIL backend's only body lowering (D1510)

The per-function AST fallback is gone: `viaTirRequested` and `strictFor` are deleted, a function the typed IR cannot lower is `I0004` in every build, `LYRIC_MSIL_VIA_TIR=0` and `LYRIC_MSIL_TIR_STRICT` are not read, and `--no-via-tir` is an error for `--target dotnet`. The e2e scripts that compared the AST and typed-IR builds check the specified output instead; `msil-skip-ast-mono-e2e.sh` is deleted; `msil-impl-inherits-foreign-e2e.sh` pins #9043's dotnet half (restored and sibling).
