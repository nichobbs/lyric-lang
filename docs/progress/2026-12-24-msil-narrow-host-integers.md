# 2026-12-24 - MSIL lowers narrow host integer arguments from the typed IR (docs/70 phase 4c part 26, D1451)

An `Int` or `Long` passed to a host `SByte`, `Int16`, `UInt16`, `UInt32` or `UInt64` parameter lowers from the typed IR with the range check of the AST path (`OverflowException` outside the range). Fixture `scripts/ci/msil-via-tir/narrowhost.l`.

Remaining in `auto_ffi_self_test` under strict mode: generic static members, a `ValueTuple` local, `JsonDocument.Parse`, a host call whose result is a `Char` constant.
