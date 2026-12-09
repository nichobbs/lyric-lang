# D1257: the JVM TIR lowering matches an AST specialisation copy to its instance under every package abbreviation of its type arguments, and lowers a function of another package used as a value (docs/70 phase 4b)

**Status:** accepted; implemented. Extends D1039 and D1150 (instances found under the AST lowering's spelling), D1001 (where an instance is placed) and D1255 (the JVM census).

## Context

The JVM code generator asks the lowering for each function by the name the AST path gave it and takes the TIR body when one answers to that name (`tirTryFunction`). The AST path names an instance of a generic `base__A__B`, each type argument written as the source spelled it: with the package qualified as far as it had to be to tell two types of one short name apart (`Customers.List.Logic::Msg` is `Msg`, `Logic_Msg` or `Customers_List_Logic_Msg`), which the TIR does not keep. On `examples/ui-customers` that left `Customers.App` at 2 of 107 functions lowered: 52 copies with "no TIR body" (the spelling matched no instance), 51 "an overloaded function" (several instances answered to one short name), and two reads of another package's `update` as a value ("a global read ... which is not a val of the unit").

## Decision

1. `astNameAdmits(head, copyName)` accepts the copy name when the base matches and each type argument, `__`-separated, is any of its spellings (`astTypeSpellings`: every suffix of the package path joined with `_`, an application with every combination of its head's and arguments' spellings). `tirTryFunction` takes the instances it admits as candidates.
2. When several instances are candidates, the copy is the one spelled with the whole package path (`TirFnName.fullName`), else the one whose lowered descriptor is the copy's, and only when exactly one agrees (`wholePathSpelled`, `sameDescriptor`); otherwise the function stays an overloaded function on the AST path, as before. Two instances of one short name with the same erased descriptor are not told apart by guessing: a wrong guess would swap function bodies.
3. A call of an instance is linked under its short, two-segment and whole-path names, and an instance whose short name several instances share is linked under its whole-path name when that is unique (`callees`, `calleeByName`).
4. A global read whose key has a parameter list (`Pkg::update(Model,Msg)`: a val's has none) is a function reference even when the unit has no function entry for it (`lowerGlobalRead`), as a call of it is linked.
5. `LYRIC_JVM_VIA_TIR_TRACE=1` prints, for a copy with no match, the instances of the same generic the unit holds and the names they answer to.

## Result

`Customers.App`: 2 -> 63 of 107 lowered; "no TIR body" 52 -> 0; "overloaded" 51 -> 44; the function-reference failures are gone. The 44 left are copies of one short name whose instances have one erased descriptor. The AST path itself shares one copy between two types of one short name in a generic's instances (a `ClassCastException` on `--no-via-tir` for two aliased `Msg` types through `unbox(box(x))`), so such copies cannot be matched safely until the copy's name carries the whole-path key at the copy site (follow-up).

## Verification

`scripts/ci/jvm-via-tir-e2e.sh` runs the `crosspkgvalue` project (a generic of a third package instantiated at types of two packages and a function of another package used as a value: 7 of 7 lowered from TIR, output identical to the AST path's); `tir_lower_names_jvm_self_test.l` covers `astNameAdmits`.
