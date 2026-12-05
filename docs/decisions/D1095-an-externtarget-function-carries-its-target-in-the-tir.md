# D1095 - An `@externTarget` function carries its target in the TIR

**Status:** shipped

An `@externTarget` function is a body-less `TFnDecl` (D473), so a backend that emits the function as a stub over the host member (the body-less stubs of the MSIL census, 145 over the compiler and stdlib closure) had nothing to read the member from. `TFnDecl.externTarget` is the `"Type.Member"` string of the annotation, set by the builder, kept by `Tir.Mono` in instances and by contract elaboration, and empty for every other function. It is data only: no pass or verifier rule reads it, and a backend decides how to emit the stub. Pinned by `tir_build_self_test.l`.
