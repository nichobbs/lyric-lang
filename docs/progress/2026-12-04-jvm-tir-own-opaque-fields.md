# JVM TIR lowering: fields of an opaque type read in its own package (D1026)

The TIR lowering reads a field of an opaque type declared by the unit through its `$name` accessor instead of falling back. `Std.Http` lowers 52 of 74 functions (41 before). Constructions, copies and field writes of an opaque type remain on the AST path. Pinned by `scripts/ci/jvm-via-tir/ownopaque.l`.
