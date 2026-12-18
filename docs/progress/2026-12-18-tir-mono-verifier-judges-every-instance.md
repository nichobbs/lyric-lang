# Tir.Mono: the verifier judges every instance (#10004)

The last exemption of the verifier in `Tir.Mono`, `field-exists` for an instance at a length of an imported opaque value-generic type, is removed (`isKnownVerifierGap`, `carriedInsts` and `lengthInsts` are gone): D1492 made the verifier skip a field read of a type whose fields the loaded packages do not tell, so the instance of `VgLib::Win.sum[2]` passes. `value-generic-record-e2e.sh` (JVM, dotnet, native) is the regression test.
