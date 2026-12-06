# D1136: Tuples, destructuring `let`, union equality, map element reads, `List.clear` and the constants of restored packages are lowered from TIR on dotnet (docs/70 phase 4c, part 7, slice 4)

**Status:** accepted; implemented. Extends D961 and D968.

## Context

After D1133 to D1135 the census over the compiler and standard library closure (13788 of 15315 functions lowered) named, besides the functions the AST path synthesises, tuples (a `result of type (A, B)`, 40 or so uses), a `let` that destructures (44), `==` and `!=` on unions (about 90), `Map` element reads (`m[k]`), `List.clear` (20) and the literal constants of restored packages (about 55, in the per-package closure build).

## Decision

1. **A tuple is the AST lowering's `Lyric.Internal.LyricTuple`**, a `List<object>` with each element boxed, and its `MsilType` is `MTuple` (erased to `object` in every signature), so a tuple built by one lowering is read by the other. `XTuple` builds it; a tuple pattern reads each element through `IList.get_Item` and casts or unboxes it to the element's type (`TpTuple` in `lowerPatTest`, nested tuples included).
2. **A destructuring `let` of an irrefutable tuple or record pattern** stores the initializer in a local and binds the pattern from it, as a `match` arm does; a refutable pattern in a `let` stays a counted fallback.
3. **`==` and `!=` on a union of the unit** are `Object.Equals(a, b)`, the structural comparison the AST lowering emits over the `Equals` override every case class has; a record, which may carry a derived `equals`, still falls back.
4. **A call of a function that never returns** (`Never`) is the call followed by `ldnull; throw`, which ends the path and gives the code after it the empty stack a join point needs (the AST lowering, given `if c { v } else { neverCall() }` as a value, yields the default value instead of `v`: the one AST miscompile found on the way, gone with the AST lowering).
5. **`m[k]` on a `Map`** is `Dictionary.get_Item` at the map's key and value types; **`List.clear`** is `IList.Clear` (one non-generic call for any element type, as the AST lowering does); **a constant of a restored package** is read from the `Package.NAME` key the code generator registers it under, as the AST lowering reads it.
6. **The fallback reasons name the kind**: a conversion (`CvWrapDistinct`, `CvFromHost`, ...), an index (`IkString`, `IkArray`), a host field read or write, a host property write and a host indexer are each their own line in the report, so the next census orders the remaining groups.

## Verification

`scripts/ci/msil-via-tir/tuples.l` (tuple construction, destructuring `let`, nested patterns, a tuple holding a record and a `Long`, union equality over payload and nullary cases, map reads, a function that never returns) lowers every function from TIR with output identical to the AST build. The on/off per-file diff of the tuple self-tests and `make ilverify` with the switch on are recorded in the progress entry of the day.
