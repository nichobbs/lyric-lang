# 2026-12-15 - JVM: wire binding initialisers from the typed IR (docs/70, D1444)

`Jvm.Codegen.buildWire` takes each binding initialiser from the unit's `TWireDecl` (D1443) when the typed IR lowers every member of the wire and
its field types are the AST's: `bootstrap$init$<member>` methods lowered by `tirWireInits`, members ordered by `wireBuildOrder`, reads of members
as `getstatic` of the wire class. The wire class's fields are package-private and the lambda classes of its initialisers live in its runtime package, so a closure in an initialiser reads a binding when it runs. A wire that stays
on the AST path is a census line and a strict violation (`wire fallback`); `wires lowered from TIR: N` counts the rest. `jvm-via-tir-e2e.sh`
asserts both fixtures (`wires`, `wires2`).
