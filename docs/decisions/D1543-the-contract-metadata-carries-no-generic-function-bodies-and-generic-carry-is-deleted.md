# D1543: the contract metadata carries no generic function bodies, and `generic_carry.l` is deleted (docs/70 phase 5b, #10237)

**Status:** accepted; implemented. Owner ruling of 2026-12-21: drop the carried bodies now. Follows D1175, D1176, D1208, D1232 and D1529.

## Context

A generic function's body reaches a restored consumer in two forms. The older is the contract metadata's: `Lyric.ContractMeta` wrote the body of every `pub` generic into `ContractDecl.body` as source text, with the private generic and plain helpers it reaches copied under package-unique names (`__priv_<Pkg>_<name>`, `Lyric.ContractElaborator.carryPrivateGenerics`, #8427, D215, D273), so a consumer's AST monomorphiser could specialise the body. The newer is the package interface's: `IfDecl.body` is the body as typed IR (D1175), the private functions it reaches are hidden exports (D1176) that the declaring package emits (`[LyricHidden]` on MSIL, D1205; `ACC_SYNTHETIC` on the JVM, D1222) and a consumer's `Tir.Mono` specialises from (`readCarriedBody`; MSIL D1208, JVM D1232). After D1438 (JVM) and D1528 (MSIL) nothing reads the AST copy of a restored generic.

## Decision

1. `funcDecl` writes no body: `ContractDecl.body` of a function is `None`, and the contract holds no `__priv_` copy. A generic function stays in the contract as its declaration, which is what a consumer that falls back to the contract metadata (D1541) needs to check a call.
2. `generic_carry.l` (`carryPrivateGenerics`, `carryPlainHelpersOfGenerics`, `CarriedGenerics`) is deleted. `pipeAddGenericFuncs` collects the generics of a package as written; its `carryPlainHelpers` parameter and the two carrying branches are gone, as are `pipePrivatePlainFuncItems` and `pipeIsPrivatePlainFunc` and the code of the MSIL and JVM `withGenericFuncsForContract` that copied the private helpers as written. The native bridge's sibling generics are collected as written.
3. A default method of an interface keeps its body in the contract (`reprForInterface`): that is not a generic function's body and the consumer's checker needs the member to be a default (D1541).
4. No package is special-cased (owner ruling of 2026-12-21, option C). The standard library is no exception: with no stdlib source reachable it is a restored dependency read through its package interfaces (D1551), so its generic bodies come from the interface provider as any library's do.
5. The exemption from the strict linkage lookup for `generic_carry.l`'s `__priv_` helper copies (`isGenericCarryCopyMsil`, D1552) is deleted with it.

## Consequence for older compilers

A library built by a compiler with this change has contract metadata that older compilers cannot specialise generics from: a consumer built by an older compiler sees the declaration of a `pub` generic and no body, so a call that needs a specialisation fails to compile. A library built by an older compiler still carries the bodies; a consumer built by this compiler reads the carried TIR from the interface instead and ignores them. The owner accepted the break (2026-12-21); the release that carries it republishes the ecosystem (docs/70 §12.3).

## Verification

`scripts/ci/private-helper-carry-e2e.sh` (private generic and plain helpers a `pub` generic reaches, both targets, and the module-state negative leg), the `msil-via-tir-restored*` fixtures, `restored-dependency-codegen-e2e.sh`, the cross-package self-tests, `jvm-via-tir-e2e.sh`, `msil-via-tir-e2e.sh` and the native self-tests that build source dependencies' generics.

## Left for later

The AST monomorphiser's recognition of a carried copy (`Lyric.Mono.isCarriedPlainMono`) and the `__priv_...__copy` accounting in `Msil.TirLower`'s census are dead and belong to the deletion of the AST monomorphiser; they are not touched here (they are in files the instance-type work owns).
