# D1675: a generic host class alias is built and called at its type arguments on .NET (#10387)

**Status:** accepted; implemented. Follows D1449, D1465 and D1610.

## Context

A value of a generic host alias other than `List`, `Dictionary` or `HashSet` (`Stack<T>`, `Queue<T>`) is held as `object`. Its `@externTarget` constructor built `Stack<object>` while the auto-FFI instance call cast to `Stack<int>` (`InvalidCastException`), and `.new()` referenced the open type (`TypeLoadException`).

## Decision

- Values stay typed `object`, so no signature changes.
- Every construction and `@externTarget` member of such a class uses the closed class the static types name (`TirLower.closedHostClassArgs`), as auto-FFI calls already did, so a value the host returns and a value Lyric builds are one class.
- Structs (D1465) and `AsyncLocal` (built erased by its `.cctor`) keep their representation.
- An `out` value of a closed instantiation is the caller's own slot, so a `TryGetValue` miss writes `default(V)` there, as .NET does. The erased form, where it remains, still leaves the slot alone (#9789).
