# TIR builder: an unpinned same-package generic call is the user's error (docs/70 phase 5b part 4, D1381)

`val b = newBag()` never used again, or a bare `emptyBox()`, over a same-package generic whose result mentions `T` reported `I0002 ... the checker gave no usable type` from the TIR builder. The builder now records it as a rejection (`rejectUnpinnedGenericCall`), so the function stays on the AST path and the monomorphiser refuses it as `M0002` with advice, on dotnet and the JVM. Reject corpus cases `unpinned_same_package_unused_binding` and `unpinned_same_package_bare_call`.
