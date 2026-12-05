# MSIL lowers the `Int` and `Long` bitwise methods and the wrapping `toByte` from TIR (D980)

Docs/70 phase 4c, part 4, slice 6. `and`, `or`, `xor`, `shl` and `shr` on `Int` and `Long` and `Int.toByte`/`Long.toByte` are single CLI instructions in the TIR lowering, as in the AST lowering. `scripts/ci/msil-via-tir/bitwise.l` runs both ways in `msil-via-tir-e2e.sh`. See D980.
