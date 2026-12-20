# D1264 - The JVM code generator lowers the functions only the TIR has: the equality functions of records

**Status:** shipped

Extends D1260 to D1262 and D1255 (the long tail of strict mode); first slice of the TIR-driven function list that docs/70 section 8 and D1125 name.

The code generator's function list is the AST's: each `FunctionDecl` of the file is lowered, then looks its TIR body up by name (`tirTryFunction`). `Lyric.Tir.Build` synthesises `Pkg::__lyric_eq_Name(Name,Name)` (D888) for the structural `==` of a record, which `Tir.Mono` calls where `a == b` written at a type parameter meets that record; the AST has no such function, so every caller was "a call of a function the code generator does not know" and stayed on the AST path.

- `tirOnlyFunctions` lowers each non-generic `__lyric_eq_` function of the unit's package from its TIR, under its own name, as a static method of the package's class, and `06_items.l` adds them to the package's functions after the item loop (closures and helpers they emit are drained as for any function). One that does not lower is counted with its reason.
- `calleeFor` answers a call of such a function from its key alone: the package's class, `(Pkg/Name, Pkg/Name) -> boolean`. It needs no signature in the registry, which is built from the AST, so a caller in another package links the same way.
- A generic record's equality function is instantiated by `Tir.Mono` per use and keeps its fallback until a case needs it.

`scripts/ci/jvm-via-tir/recordeq.l` (`==` at a type parameter met at a record; 3 of 3 from TIR, `true` and `false` as the AST path prints).
