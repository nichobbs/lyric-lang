# D1407: an `impl` member of an extern interface is lowered from the typed IR; one it cannot lower is a tolerated fallback (docs/70 phase 4b part 21)

**Status:** accepted; implemented. Found by running the `compiler-self-tests-jvm*` steps with the AST monomorphiser skipped, before D1406 made that the default.

## Problem

`tirOrAstImplMethod` never asked the typed IR for a member of an `impl` of an extern interface (`impl JInvocationHandler for AllTrustingHandler`): its descriptor comes from the class metadata. With the AST monomorphiser skipped, the AST body of such a member that calls a generic function (`boxAsObject(identity)` in `Std.TlsClientContext`) calls a function that has no AST copy: the class loader failed with `NoClassDefFoundError: Std/TlsClientContext/T` at run time, and the strict census did not see it, because the member was never asked.

## Decision

1. The member is asked from the typed IR like any `impl` member (`tirOrAstImplMethod`). A parameter that is an array of a class where the typed IR has an array of `Object` (`Callback[]` for a `slice[Object]`) is declared as the AST's array and read as the `Object[]` it is (`isNarrowerRefArray`; arrays are covariant).
2. A member with a primitive array parameter (`Checksum.update(byte[], ..)`) keeps the AST lowering without being asked (`hasPrimitiveArrayParam`): the typed IR's `slice[Byte]` is a boxed copy, and a member that fills its buffer would not fill the host's own array.
3. A member the typed IR cannot lower for another reason (a host method of a Maven jar the builder resolves as a built-in, `Status.Code.value()` in the gRPC interop tests) stays on the AST lowering under the reason prefix `an impl of an extern interface the typed IR does not lower yet (#10051)`, which `strictTolerated` accepts (`tirTryExternImplMethod`). #10051 tracks the family and must close before D1125 deletes the AST body lowering.

## Verification

`lyric-stdlib/tests/http_tls_client_tests.l`, `scripts/ci/stdlib-net-tests.sh jvm` and `jvm_auto_ffi_bridge_self_test.l` (the gRPC interop project) pass with the default build; every `scripts/ci/jvm-via-tir/` fixture prints the same with and without the AST monomorphiser (`jvm-skip-ast-mono-e2e.sh`).
