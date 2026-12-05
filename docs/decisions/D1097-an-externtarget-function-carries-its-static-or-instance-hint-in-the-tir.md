# D1097 - An `@externTarget` function carries its static or instance hint in the TIR

**Status:** shipped

The MSIL resolver picks the host member of an `@externTarget` function by the target string and a hint, `@externStatic` or `@externInstance` (`Msil.Ffi.hintFromAnnotations`; both written means static). D1095 put the target in the TIR; `TFnDecl.externHint` is the hint, `"static"`, `"instance"` or empty, set by the builder and kept by `Tir.Mono` and contract elaboration. With the target, the parameter types and the result type the declaration already has, a backend has everything the AST path's extern body emission reads. Data only. Pinned by `tir_build_self_test.l`.
