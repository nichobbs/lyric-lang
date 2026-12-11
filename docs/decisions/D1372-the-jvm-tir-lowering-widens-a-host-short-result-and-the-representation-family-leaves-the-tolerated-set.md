# D1372: the JVM TIR lowering widens a host `short` result, and the representation family leaves the tolerated set (docs/70 phase 5b part 4, #9921)

**Status:** accepted; implemented. Extends D1324 (a host method that answers a primitive for a box-class extern type) and closes #9921.

## Problem

#9921 listed five reasons for which a function stayed on the AST path at a representation boundary: a return value, an argument, a host call result, a `Unit` field and a `String?` operand. By the census of main's latest green push run, four of them had been fixed by the earlier parts (the conversions at returns and arguments, `Unit` fields, `String?` concatenation) and the `strictTolerated` set held only the host-result prefix. A probe of host members showed one shape that still fell back, with a reason `strictTolerated` did not name (so strict mode refused it as `J0010`): a host method that answers a `short` (`Short.parseShort`, `Short.shortValue`). The checker types the result as the extern box class `java.lang.Short` (D1324 boxes the primitive), and the `CvFromHost` conversion to the Lyric `Int` was `a host result converted from extern java.lang.Short to Int`.

## Decision

`lowerConvert`'s `CvFromHost` arm unboxes a `java.lang.Short` read as an `Int` with `Short.shortValue()`, which leaves the value widened on the stack as the AST lowering has it. The last #9921 entry, `a host call whose result is not the Lyric type's representation`, leaves `strictTolerated`: it appears in no census of the corpus (the bundled `Db.Kernel.Jvm.serializeValue` that named it lowers from TIR, all 32 of its functions), so a function that hits it again is `J0010`.

## Census

Before: `a host result converted from extern java.lang.Short to Int` (refused by strict mode) for `Short.parseShort`. After: `scripts/ci/jvm-via-tir/hostshort.l` lowers 3 of 3. `Db.Kernel.Jvm`: 32 of 32 lowered from TIR before and after.

## Verification

`hostshort` in `jvm-via-tir-e2e.sh` (output identical to the AST lowering's and as specified: `12`, `-7`, `41`); the whole `jvm-via-tir-e2e.sh`, strict mode on.
