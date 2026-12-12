# MSIL on TIR: slices of host classes (docs/70 phase 4c part 17, D1342)

A `slice[Task]` or `slice[Assembly]` has the element type the AST lowering gives it, so the four `Std.Task` and `Std.AnnotationMetaHost` functions that held one lower from TIR. A slice of `System.Object` stays on the AST path. Pinned by `scripts/ci/msil-via-tir/host_slices.l`.
