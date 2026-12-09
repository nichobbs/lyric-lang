# 2026-12-09: the JVM lowering matches AST specialisation copies under every package abbreviation (D1257)

`examples/ui-customers` `Customers.App` lowers 63 of 107 functions from TIR (2 before): AST copies whose type arguments the source qualified are matched to their instances, a call links an instance under its whole-path name, and another package's function used as a value is a function reference. 44 copies of one short name with one erased descriptor stay on the AST path until the copy's name carries the whole-path key. See D1257.
