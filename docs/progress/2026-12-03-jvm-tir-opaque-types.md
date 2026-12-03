# JVM: an opaque type of another package lowers from TIR as a reference to its class (D992)

A local, parameter or result of an `opaque type` (`Std.String.StringBuilder`, `Grpc.Types.GrpcChannel`) no longer sends the function to the AST path under `--via-tir`: the TIR lowering maps the type to the class the code generator emits for it. Construction and field access on an opaque type still fall back (they go through `$name` accessors). `scripts/ci/jvm-via-tir/opaque.l` (3 of 3 lowered, both paths identical) covers it. Interfaces and enums of other packages are separate lookups, still to do.
