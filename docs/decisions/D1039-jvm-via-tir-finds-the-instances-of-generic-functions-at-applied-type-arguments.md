# D1039 - The JVM via-TIR lowering finds instances of generic functions at applied type arguments

**Status:** shipped

`Lyric.Mono` names the instance of a generic function by mangling each type argument with `typeExprKey`: a package type is its bare name, an application `Msg[Int]` is `Msg_Int`, `T?` is `Nullable_T`, a slice `Slice_T`, a tuple `Tup_A_B`; the instance is `base__A__B`. `Jvm.TirLower.astInstanceName` reads a TIR instance key (`Pkg::viewOf[Pkg::Msg[Int]](...)`) back into that spelling, but gave up on any argument containing a bracket, parenthesis or `?`, so the instance of a generic function at a generic record type (`viewOf[Msg[Int]]`, `Ui.Host`'s `viewOf__SessionMsg_NoMsg`) never matched the AST lowering's function. Both the instance and every call to it stayed on the AST path ("no TIR body", "a call of a function the code generator does not know").

`astInstanceName` now mangles applications, nullables, slices and tuples recursively, the way `typeExprKey` spells them. An argument it does not mangle (a function type, an array length, a space) leaves the key unchanged and the function on the AST path, as before. Pinned by `tir_lower_names_jvm_self_test.l` and the `generics_nested.l` fixture of `jvm-via-tir-e2e.sh` (4 of 4 functions lowered from TIR).
