# D1610: the MSIL typed-IR lowering binds `for` patterns over slices and constructs a `List` or `Dictionary` alias from `.new()` (docs/70 phase 4c)

**Status:** accepted; implemented. Follows D1449, D1442 and D1527.

## Context

A triage of the open MSIL phase 4c issues (#9859, #9923, #10043 to #10047) after the AST body lowering was deleted (D1527) found two shapes that are still a build error (`I0004`):

- `for (k, v) in s` where `s` is a `slice` of tuples. `lowerForSlice` bound only a plain name, while `lowerForList`, the host loop and the generator loop already bind irrefutable patterns.
- `HostList.new()` on a generic extern alias (`extern type HostList[T] = "System.Collections.Generic.List`1"`). The constructor's owner is the open host type, so the plan resolved the open `.ctor` and returned the open class, which is not the closed `List<E>` that D1449 makes the alias's representation.

## Decision

- `lowerForSlice` reads the element into a local and lowers the pattern's bindings, as `lowerForList` does.
- A `.new()` call on a `List` or `Dictionary` alias takes its type arguments from the call's result type (the closed `List<E>` or `Dictionary<K, V>` of D1449) and is planned as a `newobj` of the `.ctor` member reference on the closed `TypeSpec` (`hostGenericMemberPlanMsil`).
- Other generic host types (`Stack<T>`, `Queue<T>`) are not covered: their values are still erased to `<object>` where a generic alias types them, so constructing them closed would not agree with the other paths. They stay a build error (`I0004`) and are tracked in their own issue.

## Verification

`generic_extern_param_self_test.l` (`.new()` on a list alias, with and without a capacity, and on a dictionary alias) and `pattern_lowering_self_test.l` (a tuple pattern over a slice, also run on the JVM).
