# D1435: an extern-interface member with a primitive array parameter or result is lowered from the typed IR for every element type (docs/70 phase 4b part 23)

**Status:** accepted; implemented. Third slice of family 3 (#10051) of D1125; follows D1433.

## Problem

D1433 lowered the `impl` members of a host interface whose parameter is a `byte[]`; `int[]`, `long[]`, `double[]`, `float[]`, `boolean[]` and `char[]` stayed on the AST lowering (`hasUnsupportedPrimitiveArrayParam`). That lowering declares the slot with the host's array type but reads the elements as an `Object[]`, so any such member that reads an element fails verification at class load (`aaload` on an `int[]`); only a member that ignores the array's contents ran. Deleting the AST lowering (D1125) would otherwise have made those members unsupported.

## Decision

`hostPrimArrayElem` generalises D1433's `isHostByteArray` to every element type the typed IR has a slice of: the slot keeps the host's array type and `__lyricBoxArr_<X>(<X>[])` converts it once on entry to the `Object[]` of boxed elements a `slice[T]` is (`Byte` keeps `__lyricBoxBytes`). The helper is a static of the unit's class, emitted when used (`makeBoxArrHelperFunc`, over `emitArrayLoad` and `boxIfNeeded`, the conversions of the existing `__lyricArrToList_<X>`). An `in` slice is never written, so nothing is copied back. The result side is the same in reverse (`narrowArrayResult`): a member returning `int[]`, `long[]`, `double[]`, `float[]`, `boolean[]` or `char[]` converts its slice on every way out through `__lyricUnboxArr_<X>(Object[])` (`__lyricToByteArray` stays the `byte[]` one, D1422). The AST lowering returned the `Object[]` where the interface wants the primitive array and failed to verify. `short[]` has no Lyric element type: D1436.

## Verification

`scripts/ci/jvm-via-tir/externprimarrays.l`, an `impl` of a javac-built interface (`scripts/ci/jvm-via-tir/externprim/`, a jar the scripts build and name in `LYRIC_FFI_JARS`) with one parameter of each element type that sums or concatenates the elements: every function lowers from the typed IR and the output is the specified one (`check_tir_output`: the AST baseline fails verification on the element reads). `externprimreturns.l` returns one array of each element type from the members of an `Src` impl and the host reads them back.
