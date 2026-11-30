# Native TIR binds a unit's generic-instance copy to the instance the unit calls (docs/70 phase 4a, D910)

## What shipped

- A generic instance whose AST name is shared across packages (`heading__Msg`) is lowered, in each package, from the instance that package's own code calls, so the UI app's `heading[Customers.List.Logic.Msg]` and `heading[Customers.Edit.Logic.Msg]` lower from TIR with no fallback. Strict mode (D909) had reported them on arm64.
- D907's reading of this as an AST-path miscompile is corrected in D910: the AST path keeps one copy per asking package; the defect was which instance the TIR side lowered the copy from.
