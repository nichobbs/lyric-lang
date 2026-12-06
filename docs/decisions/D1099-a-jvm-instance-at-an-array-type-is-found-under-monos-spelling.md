# D1099 - A JVM instance at an array type is found under Mono's spelling

**Status:** shipped

`Lyric.Mono` names the instance of a generic function at `array[2, Int]` by the type's key, `Arr` and the length as a value argument, `_` and the element's key: `wrap__ArrV2_Int`. `Jvm.TirLower.astTypeKey` read the TIR key's `array[2,Int]` as an application and gave `array_2_Int`, which finds no function, so the instance and its calls stayed on the AST path ("no TIR body", "a call of a function the code generator does not know"). `astArrayKey` spells `array[N,T]` as `ArrV<N>_<key of T>` when the length is a literal and the element is one `astTypeKey` mangles; any other array leaves the function on the AST path as before. Pinned by `tir_lower_names_jvm_self_test.l` and the `arrayinst` fixture of `jvm-via-tir-e2e.sh` (3 of 3 functions lowered from TIR, 1 of 3 before).
