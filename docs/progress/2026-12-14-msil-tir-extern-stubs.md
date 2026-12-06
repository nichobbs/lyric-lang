# 2026-12-14: MSIL via-TIR emits `@externTarget` stubs from their TIR types (D1163)

docs/70 phase 4c, part 9, slice 1.

- D1163: `emitExternTargetBody` is split into an AST front half and a shared emission over a new `ExternStub` record (the generic extern helpers take it instead of the `FunctionDecl`); a TIR front half (`externStubOfTirMsil`, from `TFnDecl.externTarget`/`externHint` and the TIR types) is used when it agrees with the AST one, otherwise the function is counted with its reason. Fixtures `scripts/ci/msil-via-tir/externstubs.l` and `externstubs_nullable.l`; `hostiter.l` now lowers every function.

lyric-stdlib: the 12 `no body` stub fallbacks are gone (10 lowered from TIR, 2 counted: `taskFactoryStartNew` for its function-typed parameter, `hostConsoleReadLine` for its nullable result). With the lowering off the output of five libraries is byte-identical.
