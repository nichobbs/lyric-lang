# D1436: an `out` or `inout` parameter, or a `short[]`, of an `impl` member of a host interface is refused with J014 and J015 (docs/70 phase 4b part 23)

**Status:** accepted; implemented. Last two shapes of family 3 (#10051) of D1125.

## Problem

Two shapes of an `impl` member of a host interface crashed at run time on both the AST and the typed IR lowering, so neither could be the one deleting the other:

- an `out` or `inout` parameter (`func fill(buf: inout slice[Int])`): the member is emitted with a `Lyric$Ref$<K>` cell parameter, which no host method has, so the class does not implement the interface method and the first call throws `ClassCastException` (AST) or `NoClassDefFoundError` (typed IR). A slice is never written in place and the host's array is not a cell, so there is nothing to copy back into.
- a `short[]` parameter or result: the member's own descriptor comes from its Lyric types (`int[]` for a `slice[Int]`), the interface's slot from its class metadata (`[S`), and Lyric has no `Short` element to read or build the array with; the synthesised bridge to the slot casts an `int[]` to a `short[]` and fails at run time.

## Decision

The build aborts the way J013 does:

- **J014**: an `out` or `inout` parameter (array or scalar) of an `impl` member of a host interface cannot cross the host boundary. `validateExternImplMemberJvm` (`06_items.l`) checks it before each member of an `impl` of an extern interface is lowered, on both lowerings.
- **J015**: a `short[]` parameter or result of an `impl` member of a host interface, found where the slot is read from the interface's class metadata (`externIfaceSlotJvm`).

Both name the member, the target class and the parameter, and say what to write instead. `hasUnsupportedPrimitiveArrayParam` (D1433/D1435's gate) and the unused `hasPrimitiveArrayParam` are deleted: with J015, every primitive array a member can take or return is lowered from the typed IR.

## Verification

`scripts/ci/jvm-via-tir/rejects/externinout.l` (J014) and `externshort.l` (J015), over the jar `scripts/ci/jvm-via-tir/externprim/` builds, are refused with their codes by `jvm-via-tir-e2e.sh` (`check_rejects`). The compile-fail corpus (`lyric check`) does not cover them: J codes are `--target jvm` code generation errors, as J013 is. Documented in `docs/01` next to J013 and in the book's JVM diagnostics table (appendix B).
