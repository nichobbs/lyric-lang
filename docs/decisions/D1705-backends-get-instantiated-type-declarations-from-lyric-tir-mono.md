# D1705 - Backends get instantiated type declarations from `Lyric.Tir.Mono` (#10408)

**Status:** accepted; implemented. Refines D1615's `instantiateTypeDecl`.

## Problem

`Lyric.Tir.instantiateTypeDecl` substituted a generic type's arguments for the backends, and each backend separately rebuilt the per-length classes of value-generic types (`Ring__V3`) from their names: three name parsers that disagreed on a declared name holding `__V`. The intent of #10408 was for the monomorphiser to emit the instantiated declarations of its own instances.

## Decision

Instantiation lives in `Lyric.Tir.Mono` (`mono_decls.l`): `instantiateTypeDecl`, and `perLengthDecl`, which the MSIL, JVM and native backends use for per-length classes. The monomorphiser does not emit a table of instantiated declarations: a declared field or signature can name an instance that no body uses, so the set a backend needs is not the set of instances the monomorphiser makes, and emitting every signature's instances would add instances nobody uses. A backend asks for the instance it meets and substitutes nothing itself.
