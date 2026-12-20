# D1422: an extern-interface member that returns an array is lowered from the typed IR and converts the slice on every way out (docs/70 phase 4b part 22)

**Status:** accepted; implemented. First slice of family 3 (#10051) of D1125; extends D1407.

## Problem

An `impl` member of a host interface whose method returns an array (`Key.getEncoded(): byte[]`, `X509TrustManager.getAcceptedIssuers(): X509Certificate[]`) has the host's descriptor, but the typed IR's result is a Lyric slice, a boxed `Object[]`. `tirTryExternImplMethod` found the descriptors different and left the member on the AST lowering under the tolerated reason of #10051.

## Decision

`lowerTirFunctionWith` takes the host's result type when it is an array the slice converts to (`isNarrowableRet`: a `T[]` of a class where the typed IR has `Object[]`, or a `byte[]`): the member is declared with the host's descriptor and `LCtx.retNarrow` records it, and every way out of the member (`emitMemberReturn`: the final value and each `return`) converts the slice first. A `byte[]` is built by `__lyricToByteArray` (unboxing each `Byte`), a `T[]` by `__lyricRefArray` (`Arrays.copyOf` with the class of an empty `T[]`); both are static helpers of the unit's class, emitted when used like `__lyricCharAt`. Any other host array result stays on the AST path with its reason.

Still tracked in #10051: a primitive-array parameter of a member (`Checksum.update(byte[], ..)`: the host may fill it in place) and a host method of a Maven jar the builder resolves as a builtin (`ResponseObserver.onError`).

## Verification

`scripts/ci/jvm-via-tir/externarrays.l` (7 of 7 from TIR, identical output on both lowerings): a `Key` whose `getEncoded` returns from two exits and an `X509TrustManager` whose `getAcceptedIssuers` returns the empty slice.
