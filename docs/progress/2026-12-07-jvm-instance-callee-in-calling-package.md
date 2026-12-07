# 2026-12-07: a JVM TIR call of another package's generic links the AST specialisation in the calling package (D1210)

docs/70 phase 3c part 11, slice 2.

- `Jvm.TirLower.calleeFor` tries the package being lowered before the declaring package for an instance of another package's generic. `examples/ui-customers` lowers 15 more functions of `Customers.Edit.Logic`, `Customers.Edit.View` and `Customers.List.Logic`.
- Instances the AST lowering never specialised (`.isSome` on a generic call's result) keep the fallback until the JVM strict mode drives emission from TIR.
