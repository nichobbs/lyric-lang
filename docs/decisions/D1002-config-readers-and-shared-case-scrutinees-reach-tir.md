# D1002 - A config field's reader is checked and built like any function, and a shared-case scrutinee is settled against its arms

**Status:** accepted, implemented in `Lyric.LlvmBridge`, `Lyric.TypeChecker` and `Lyric.LlvmCodegen` (docs/70 phase 3c, the "no TIR body" and "match not proven exhaustive" groups of the native strict census of 2026-12-02, #8613)

## Decision

The strict native census (`LYRIC_NATIVE_TIR_TRACE=1`) listed 109 functions with "no TIR body" and 18 matches "not proven exhaustive". None was a gap in a construct the builder cannot express; each was a function or a verdict the builder never received.

- **Config field readers (`__lyric_mvinit_<Block>__<field>`).** `lowerConfigBlocksNative` ran after the middle end, so the function reading a field through `Std.ConfigHost` was an AST item the TIR never saw (71 entries in `llvm_config_self_test.l`, the 20 `__lyric_mvinit_GrpcServer__*` of `linalg_tests.l`). The step is split around the check. `hoistConfigReaders` runs where `hoistModuleValInits` runs, before the check, and adds each field's reader function and `import Std.ConfigHost`; the block stays for the check to validate (G0009, G0010, G0013), and the reader is typed and built like any function. `lowerConfigBlocksNative` after the check only turns each field into the module-level `val Block.field` holding the call of that function.
- **A `match` on a bare case name that several enums share.** `match Green { case Red ... case Green ... }` where another enum (here another package's) also declares `Green`: the read is a shared-case `TyError` (a scrutinee has no expected type to tell the owners apart), the exhaustiveness proof ran on `<error>` and was `false`, and the native lowering refused the match. `settleSharedCaseScrutinee` gives the proof the first owner whose cases include every case the arms test (the first owner is the enum the name resolves to where it is read, the choice `sharedCaseTypeAgainst` already makes for an expected type that does not own the case). Nothing else changes: the scrutinee's recorded type, the T0016 check and every other scrutinee are as before.
- **`__lyric_str_N` and `__lyric_cov_N`** (the checker's structural-`toString` renderers and covariant conversions) are appended to the AST after the TIR is built and have no TIR body by design: TIR carries the `toString` of the structured type and `CvCovariant` as nodes. The native census no longer counts them; the exemption is documented at its site and goes with the AST path once the native lowering handles those two nodes.

## Tests

`scripts/ci/native-via-tir-e2e.sh`: `native-via-tir/config.l` (every field type, both paths the same output, no fallback) and the `native-via-tir/sharedcase` project (two packages whose enums share case names, both `match Green` forms, no fallback).

## Consequences

Native census groups cleared: all `__lyric_mvinit_*` (config), `a match the builder did not prove exhaustive` and the 36 `__lyric_str_`/`__lyric_cov_` entries; what remains of "no TIR body" is none.
