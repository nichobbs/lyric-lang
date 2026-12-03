# Native lowers the upcast of a generic record instance from TIR (D1016)

An instance of a generic record or union that implements an interface through `impl[T] I for R[T]` (`Pair[Int]` to `Shows`) now gets its vtable when the instance is registered for the TIR lowering, as the AST path builds it on the first upcast, so the `CvUpcast` lowers from TIR on `--target native` (docs/70 phase 4a, #8613). A by-value instance carries its box type. `generic_impl_self_test.l` lowers 5 of 5 functions from TIR and the lyric-ui widget plugin e2e has no AST-path function left. See D1016.
