# D1563: a dot-named function's DefPath segment is marked, so it never shares a key with a method of its type (docs/70 phase 5c, format 15)

**Status:** accepted; the key change is implemented. The rest of format 15 (D1565) is open. Follows D1492 and D1565.

## Context

A type's package may declare both a method in the type's body and a dot-named function of one name and one signature (docs/01, dot-named functions): `o.m()` binds the body method, `Type.m(o)` the function. Both were given the DefPath `Pkg::Type::m(..)`. The package interface then held two declarations under one key, with one default between them, so a consumer's checker fell back to the contract metadata (`keysUnique`), which D1565 removes.

A dot-named function's default is also never recorded in an interface: the builder files it under the key the checker names the function by (`Pkg::Type.m(..)`), and the writer looks it up under the declaration's path (#10319).

Separately, an item built from an interface held the literal `0` for a defaulted parameter or field whose value the interface did not carry, so a consumer that failed to find one passed `0`. A generic protected type recorded no field defaults at all, and its constructor takes every field: a consumer's `Cell[String]()` passed `0` for `var n: Int = 1`.

## Decision

1. **A dot-named function's last segment is `name!fn(..)`** (`Lyric.Resolve.dottedDefPath`, `Lyric.Symbols.dottedSegmentMark`), always, whether or not a method of that signature exists. A key that depends on which other members exist is not stable: adding a body method in a later version of a library would rename the function for every consumer. `Lyric.Symbols.segmentName` reads the name a segment spells.
2. The key the checker names the function by is unchanged (`Pkg::Type.m(..)`); `dottedToMemberKey` maps it to the marked declaration key.
3. A dot-named function's defaults are still not recorded, and D1561 item 4's exception for them stands. Carrying them waits for the fix of a default that reads a module `val` (#10319): a package with one is read from its contract metadata only while a dot-named default is unrecorded.
4. A declaration built from an interface marks each defaulted parameter and field with `panic("__lyric_uncarried_default")` (`Lyric.Parser.isUncarriedDefaultMark`). The value comes from the interface's recorded default, and a call that needs one the interface does not carry is `I0017`.
5. A generic protected type records each field default that builds without the type's parameters.
6. A reader also accepts the unmarked key of an interface written before format 15, for a declaration that is not one of its type's own body members.

## Verification

`scripts/ci/dotted-method-collision-e2e.sh` (the two defaults and the two generic bodies, in the declaring package and in an application that restores the built library); `restored_default_args_self_test.l` (the generic protected default, dotnet and JVM); `iface_build_self_test.l`.
