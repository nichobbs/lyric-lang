# D1213: an instance of a generic taken from a carried body lives in the package that first calls it, and the provider is asked once per generic (docs/70 phase 3c part 11)

**Status:** accepted; implemented. Extends D1211; the placement is the coordinator's answer to the backends' question (an instance specialised from a carried body lives in the consumer, as in D990 and D1210).

## Decision

`MonoResult.carriedHome` records, for each generic whose body came from the provider, the package whose function first called it (`MCtx.fnPkg`, from the function being rewritten). `homePackageOf`, so `instancesByPackage`, places such an instance in that package instead of the instances package; a generic called only from another instance (no package function in the call chain at the first request) stays in the instances package. A generic the provider has no body for is remembered (`carriedMissing`), so a provider that decodes an interface body is asked once, not once per call. D1211's other behaviour is unchanged.

## Verification

`tir_mono_self_test.l`: a carried generic that calls another carried generic instantiates both and the first lands in the consumer's package; a provider that answers `None` is asked once for two calls.
