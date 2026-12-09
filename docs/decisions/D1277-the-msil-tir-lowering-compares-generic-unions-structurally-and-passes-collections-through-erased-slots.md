# D1277 - the MSIL TIR lowering compares generic unions structurally and passes collections through erased slots

**Status:** accepted; implemented (docs/70 phase 4c part 14). Extends D1136 (union equality) and D1258 (erased call results), from the compiler-closure census (13385 of 13741 functions lowered, 26 not counting the AST monomorphiser's copies).

## Decision

- `==` and `!=` on two instances of a generic union (`Option[Int]`, `Option[Msil.Lowering::MsilType]`) call `Object.Equals` as a union of the unit does, through the `Equals` override every case class carries; `!=` is its negation.
- A `List` or `Map` passed to a parameter the callee registered as erased `object` is the same reference (`slotTyAgrees`), and an erased `object` call result the checker types as a `List` or `Map` (a list of tuples, `Lyric.Cli.parseDtsFunctions`) is narrowed with the collection's `castclass` like a closed generic class.

## Verification

`msil-via-tir-e2e.sh`: the new `option_eq.l` compares both paths over `Option[Int]` and `Option[String]` (equal, unequal, `None`).
