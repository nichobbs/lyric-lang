# JVM on TIR: a host result is unboxed only from Object or the box class (docs/70 phase 4b part 17, D1336)

The unbox of a host result read as a scalar (D1324) now applies to `Object` and the target primitive's own box class only; any other class is a lowering mismatch that keeps the function on the AST path. The negative fixture for a lambda writing a captured `inout` parameter is not writable: the checker rejects it (T0087, D183).
