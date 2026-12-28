# D1610: the MSIL typed-IR lowering binds `for` patterns over slices, constructs a `List` or `Dictionary` alias from `.new()`, and narrows reads of a `Map` that holds its elements as `object` (docs/70 phase 4c)

**Status:** accepted; implemented. Follows D1449, D1442 and D1527.

## Context

A triage of the open MSIL phase 4c issues (#9859, #9923, #10043 to #10047) after the AST body lowering was deleted (D1527) found three shapes that are still a build error (`I0004`):

- `for (k, v) in s` where `s` is a `slice` of tuples. `lowerForSlice` bound only a plain name, while `lowerForList`, the host loop and the generator loop already bind irrefutable patterns.
- `HostList.new()` on a generic extern alias (`extern type HostList[T] = "System.Collections.Generic.List`1"`). The constructor's owner is the open host type, so the plan resolved the open `.ctor` and returned the open class, which is not the closed `List<E>` that D1449 makes the alias's representation.

- Reads of a `Map` whose key or value is a tuple. Such a map is a `Dictionary<object, object>` (D1466), but the inlined and instantiated `mapGet`, an index read and a compound assignment `m[k] += v` expected the typed value.

## Decision

- `lowerForSlice` reads the element into a local and lowers the pattern's bindings, as `lowerForList` does.
- A `.new()` call on a `List` or `Dictionary` alias takes its type arguments from the call's result type (the closed `List<E>` or `Dictionary<K, V>` of D1449) and is planned as a `newobj` of the `.ctor` member reference on the closed `TypeSpec` (`hostGenericMemberPlanMsil`).
- Other generic host types (`Stack<T>`, `Queue<T>`) are not covered: their values are still erased to `<object>` where a generic alias types them, so constructing them closed would not agree with the other paths. They stay a build error (`I0004`) and are tracked in their own issue.

- A read from an `object`-holding map is narrowed to the value's type after it is read (`mapGet`, `m[k]`, `m[k] op= v`, which also boxes the result back). The `out` argument of `tryGetValue` uses the existing `object&` temporary (`erasedByrefTemp`, now also for tuples and value types); a value type is unboxed only when the lookup wrote one.

## Verification

`generic_extern_param_self_test.l` (`.new()` on a list alias, with and without a capacity, and on a dictionary alias) and `pattern_lowering_self_test.l` (a tuple pattern over a slice; `mapGet`, index reads, compound assignment and key and value iteration over maps with tuple keys or values; also run on the JVM).
