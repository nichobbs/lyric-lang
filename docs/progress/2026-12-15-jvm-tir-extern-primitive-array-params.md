# JVM: extern-interface members with primitive array parameters and results lower from the typed IR; J014 and J015 (docs/70 phase 4b part 23, D1435, D1436)

`int[]`, `long[]`, `double[]`, `float[]`, `boolean[]` and `char[]` parameters of an `impl` member of a host interface keep the host's array slot and are boxed once on entry (`__lyricBoxArr_<X>`, D1433's mechanism for `byte[]`); results of those types are unboxed on every way out (`__lyricUnboxArr_<X>`, D1422's). The AST lowering failed to verify any such member that read the elements or returned a non-`byte[]` array. Fixtures `externprimarrays.l` and `externprimreturns.l`.

An `out` or `inout` parameter and a `short[]` of such a member crashed at run time on both lowerings; they are now build errors J014 and J015 (D1436), with reject fixtures under `scripts/ci/jvm-via-tir/rejects/`.
