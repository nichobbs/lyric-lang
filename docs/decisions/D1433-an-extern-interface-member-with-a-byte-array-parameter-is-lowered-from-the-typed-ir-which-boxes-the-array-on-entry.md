# D1433: an extern-interface member with a `byte[]` parameter is lowered from the typed IR, which boxes the array once on entry (docs/70 phase 4b part 22)

**Status:** accepted; implemented. Second slice of family 3 (#10051) of D1125; follows D1422.

## Problem

An `impl` member of a host interface whose method takes a `byte[]` (`Checksum.update(byte[], int, int)`) has the host's descriptor, but the typed IR reads the parameter as a Lyric `slice[Byte]`, a boxed `Object[]`. `tirFirstImplMethod` refused every member with a primitive array parameter, so these stayed on the AST lowering.

## Decision

`lowerTirFunctionWith` declares such a parameter with the host's `byte[]` type (`isHostByteArray`) and converts it once on entry: `__lyricBoxBytes(byte[])` returns the `Object[]` of boxed `Byte`s, stored in the slot the body reads for the parameter. The helper is a static of the unit's class, emitted when used. The body reads and indexes the copy; an `in` parameter is not written, so nothing is copied back. A primitive array parameter of another element type (`int[]`, `long[]`, `double[]`, ..) and an `out` or `inout` array stay on the AST path, tracked on #10051 with the host-builtin shape (`ResponseObserver.onError`).

## Verification

`externbytes.l` now lowers 6 of 6 from TIR (its `update(byte[], int, int)` included), identical output on both lowerings. `externbytesread.l` reads `b[off]` of the parameter: the typed IR prints 15, while the AST lowering's own body fails verification on that read (`aaload` on a `byte[]`), so the script checks only the typed IR's output (`check_tir_output`).
