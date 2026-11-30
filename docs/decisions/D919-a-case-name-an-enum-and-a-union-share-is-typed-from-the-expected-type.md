# D919 - A case name an enum and a union of one package share is typed from the expected type

**Status:** accepted, implemented in `Lyric.TypeChecker` (docs/70 phase 3c; #9544, found by phase 4a part 14 moving `llvm_enum_case_resolve_self_test.l` off the direct native entry)

## Decision

docs/01 (the enums section, #8652) says a case name two symbols share is typed from the expected type or scrutinee. The checker did that for a name two enums share, but a name an enum and a union share (`case Ready` in `enum Status` and in `union Wrapper`) was read as the union whichever type was expected: `var s: Status = Ready` was T0061, `val s: Status = Ready` T0060 and `statusToInt(Ready)` T0043, on every target.

1. A payload-less union case and an enum case of one package that share a name are now a shared case: the bare name has the shared-case type (`tyErrorSharedCase`) whose owners are the enum and the union, and the expected type picks the owner, as it does for two enums. The node is recorded as that type's case (`recordQualifiedEnumCaseRef`, which now also reads a union case).
2. **The backends read the type the checker chose.** Typing alone was not enough: the JVM resolved a bare shared name to the union's case and MSIL to the enum's, whichever type was expected (a ClassCastException and an invalid-IL failure). The checker records the type each such read settled on (`SymbolTable.qualifiedCaseReads`, keyed by the node: bindings, arguments and the other expected-type sites), and `Lyric.Pipeline.qualifySharedCaseReads` writes the read as `Type.Case` before the backends and the TIR builder see it, keeping the node's `NodeId` so the recorded case is still the node's. Every target then builds the case of the same type. A bare name in a `match` arm is the pattern rule (#8421) and unchanged.
3. The rule is bounded to one package: a union case another package's enum shares (the stdlib `Option`'s `None` against a user enum's `None`) and a union case with a payload keep their own rules, so no existing program's bare `None` or `Some` changes.

## Tests

`typechecker_self_test.l`: the issue's program (enum expected, union expected, in a `var`, a `val` and an argument) has no error; a shared case read against `Int` is still rejected.
