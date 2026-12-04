# D974: the MSIL TIR lowering covers the standard library's `Option` and `Map` helpers, more `String` members, enums of other packages and element assignment (docs/70 phase 4c)

Status: accepted; shipped. Slice 17 of the plan of D961, third of part 2. Of the fallbacks of the compiler and standard library closure, 862 functions called `mapGet`, 107 `mapKeys`, 82 `isSome`, 28 `isNone` and 17 `unwrapOr`, each a call of a generic function that has no instance on the TIR path yet.

## Decision

1. **The generic helpers every program uses are lowered in place.** The instances of generic functions are the job of the `Tir.Mono` slice (D961 item 6): the AST middle end names its own copies (`mapGet__String__Int`, spelled after how the source wrote the argument, sometimes defaulted to `object`), so a TIR call cannot find them by guessing, and the TIR instances need method rows the AST-header contract does not give them. Until that slice, `Std.Collections.mapGet` (`TryGetValue`, then `Some` or `None` of the value), `Std.Core.isSome`, `isNone` (a case test) and `unwrapOr` (case test, field read) are emitted at the call site from the types the node carries, with the `Option` layouts of D972. The helpers' arguments are evaluated first and in order, as for a call. Any other generic function is still a counted fallback. These inlines stay valid after the instances land (they avoid a call), and a function the instance slice makes redundant is deleted with it.
2. **`String` members.** `startsWith`, `endsWith` and `indexOf` (the raw search, `-1` when absent; ordinal comparison, `StringComparison.Ordinal`), `replace`, `trim`, `trimStart`, `trimEnd`, `toUpper` and `toLower` call the `String` members the AST lowering registered; `TirTokens` gains the tokens.
3. **Enums of other packages.** `TirExtern` gains `ExEnum` and `ExEnumCase` (read from `enumTypeDeclarers` and `enumCaseOrdinalsByPkgType`): an enum of the standard library or a restored package is an `Int`, its cases ordinals, its `==` an integer compare, as the unit's own enums are.
4. **Element assignment.** `list[i] = v` and `map[k] = v` are `set_Item` (`LoSetItem`, `DoSetItem`); a compound assignment to an element stays a fallback.
5. **`TirLowerEnv` stays free of a third closure field.** A record literal with three or more closure fields miscompiles in the stage-0 seed (#9682), so the `Option` layouts are data (`optionSome`, `optionNone`), not a closure.

## Verification

`scripts/ci/msil-via-tir/strings2.l`, `stdgenerics.l` (its only fallbacks are the AST middle end's instances of the helpers, which have no TIR body) run both ways in `msil-via-tir-e2e.sh`.
