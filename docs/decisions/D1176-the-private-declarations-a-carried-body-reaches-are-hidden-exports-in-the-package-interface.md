# D1176: the private declarations a carried body reaches are hidden exports in the package interface (docs/70 phase 5b, slice 5)

**Status:** accepted; implemented on the interface side. Extends D1175; the emission side belongs to 4b and 4c, the consumption side to 3c.

## Context

A carried generic body (D1175) can call a private function of its package. Docs/70 §9.4 calls such a declaration a hidden export: it is in the interface with its DefPath, a consumer can reach it from carried TIR by `SymbolId`, and the resolver never binds a name in consumer source to it. Today `generic_carry.l` copies private generic helpers under package-unique names (`__priv_<Pkg>_<name>`) into the contract metadata instead.

## Decision

1. A new visibility `IfHidden` (code 3, "hidden") on an `IfDecl`. It is never visible to name lookup.
2. The producer takes the closure of the direct callees of every carried body (the exported generics' bodies and, in turn, the bodies of the hidden generics) that are private, non-extern functions of the package with a body. Each is a declaration of the interface with hidden visibility and its normal signature. A hidden generic function carries its own body, specialised in the consumer like a `pub` generic. A hidden function that is not generic carries its signature only: it is called in place in the library's binary through its linkage name, which needs per-backend emission (`[LyricHidden]`/`ACC_SYNTHETIC`, 4b/4c; nothing is emitted by this change).
3. A private protected type is a hidden declaration too: the one kind a public signature may name without being `pub`, so its name must resolve for a consumer.
4. `Lyric.IfaceItems` rebuilds a hidden generic function as the contract metadata carries it (`pub func __priv_<Pkg>_<name>`), and a hidden protected type as an opaque anchor, so the census reaches parity with the contract metadata: the standard library 108 of 108 packages and the compiler bundle 115 of 115.
5. Nothing is deleted: `generic_carry.l` and the contract metadata's carried copies stay until Tir.Mono specialises from carried bodies and the backends emit hidden exports.
