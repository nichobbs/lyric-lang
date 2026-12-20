# D980: The `Int` and `Long` bitwise methods and the wrapping `toByte` are lowered from TIR on dotnet (docs/70 phase 4c, part 4, slice 6)

**Status:** accepted; implemented.

## Decision

`Int.and`, `Int.or`, `Int.xor`, `Int.shl`, `Int.shr` and the `Long` forms are the CLI `and`, `or`, `xor`, `shl` and `shr` (the arithmetic shift of the signed types, as the AST lowering does; the unsigned `shr` is a different builtin and stays on the AST path), the shift count an `Int`. `Int.toByte` and `Long.toByte` are `conv.u1`, which wraps modulo 256 as the AST lowering does; `Double.toByte` and `Float.toByte`, which truncate to `Int` first, and the checked conversions (`toChar`, `toNat`) are not lowered.

## Verification

`scripts/ci/msil-via-tir/bitwise.l` (6 of 6 lowered) runs both ways in `msil-via-tir-e2e.sh`.
