# 2026-12-14: MSIL via-TIR emits `@externTarget` stubs from their TIR types (D1163)

docs/70 phase 4c, part 9, slice 1.

- D1163: `emitExternTargetBody` is split into an AST front half and a shared emission over a new `ExternStub` record (the generic extern helpers take it instead of the `FunctionDecl`); a TIR front half (`externStubOfTirMsil`, from `TFnDecl.externTarget`/`externHint` and the TIR types) is used when it agrees with the AST one, otherwise the function is counted with its reason. Fixtures `scripts/ci/msil-via-tir/externstubs.l` and `externstubs_nullable.l`; `hostiter.l` now lowers every function.

lyric-stdlib: the 12 `no body` stub fallbacks are gone (10 lowered from TIR, 2 counted: `taskFactoryStartNew` for its function-typed parameter, `hostConsoleReadLine` for its nullable result). With the lowering off the output of five libraries is byte-identical.
- D1164: the TIR front half also covers function-typed parameters (named delegates and the erased `Func`/`Action`, through the new `ExternSigInfo` the AST and TIR halves both fill), bracket-suffixed extern aliases (closed `GENERICINST`), `ValueTask<T>` results and nullable results. Fixture `scripts/ci/msil-via-tir/externdelegates.l`; `externstubs_nullable.l` now lowers its stub. lyric-stdlib has no extern stub left on the AST front half. Remaining counted stubs: the generic ones over closed generic host types (24 in lyric-ws and lyric-resilience).
