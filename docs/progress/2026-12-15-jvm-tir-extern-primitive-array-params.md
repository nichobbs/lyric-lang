# JVM: extern-interface members with a primitive array parameter lower from the typed IR (docs/70 phase 4b part 23, D1435)

`int[]`, `long[]`, `double[]`, `float[]`, `boolean[]` and `char[]` parameters of an `impl` member of a host interface keep the host's array slot and are boxed once on entry (`__lyricBoxArr_<X>`, D1433's mechanism for `byte[]`). The AST lowering failed to verify any such member that read the elements. Fixture `externprimarrays.l`.
