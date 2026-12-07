# D1232: a consumer specialises a restored package's generic from a carried body only when the body is complete (docs/70 phase 3c part 12)

**Status:** accepted; implemented as a provider and a census. Extends D1211 and D1213; the placement ruling (an instance lives in the consumer, the declaring package emits the non-generic private helpers a carried body reaches as hidden exports) is the coordinator's of 2026-12-07.

## Decision

`TirBuild.readCarriedBodyForConsumer` is `readCarriedBody` that knows whether the declaring packages emit their hidden exports (`hiddenEmitted`). Until they do, a body whose calls or function values reach a function the interface lists as hidden with no body (a private non-generic helper, D1176), directly or through the carried bodies of the generics it calls, is `CarriedHeldBack`: specialising it in the consumer would call a function no package emits. A generic helper is carried with its body (and checked in turn), and a body naming only public items, generics or items of packages without a registered interface is `CarriedFound`. `Pipeline.pipeCarriedProvider` is the `monoBundleCarried` provider over the interfaces registered in `DepDefaults` (the ones the bridges register for restored dependencies), numbered with the build's interner, and it records what it held back.

The `--verify-ir` build prints `mono carried census [pkg]: N generic(s) specialised from a carried body, M held back, K verifier diagnostic(s)` beside the existing mono census, so each backend sees how many of its generic calls into restored packages the carried path would take. No backend passes the provider yet: `generic_carry.l`'s AST specialisation (D1210) stays the path until a backend emits instances from `Tir.Mono.instancesByPackage` for them and the hidden exports exist (D1173, D1175); that backend flips `hiddenEmitted` and the bridge's mono call to `monoBundleCarried` together.

## Verification

`iface_build_self_test.l`: a body that reaches a private helper is held back and found once `hiddenEmitted`; a generic helper, a body naming nothing private, and a non-generic function behave as above.
