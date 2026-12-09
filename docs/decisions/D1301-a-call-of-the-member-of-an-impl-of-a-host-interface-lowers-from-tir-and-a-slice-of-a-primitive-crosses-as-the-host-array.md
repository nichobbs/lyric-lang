# D1301: a call of a member of an `impl` of a host interface lowers from TIR, and a slice of a primitive crosses a host signature as the typed array (docs/70 phase 4b part 15)

**Status:** accepted; implemented. Extends D1260 (counted method overloads) and D991/D1024 (a `slice[Byte]` is an `Object[]` of `java.lang.Byte`).

## Problem

The census (`iface_dispatch_jvm_self_test.l`) names `a call of a function the code generator does not know: ...::$impl(JChecksum)::update(slice[Byte],Int,Int)`, and the same for a plain `update(Int)`. The member of an `impl` of a host interface (`java.util.zip.Checksum`) is written without a `self` parameter, so its TIR key counts the declared parameters, while `calleeFor` looked the overload up under `/<key arity - 1>`, which holds for the members of a Lyric interface (their key carries `self`). Every call of an overloaded member of a host-interface impl therefore stayed on the AST path. Past the lookup, a `slice[Byte]` argument reached a host `byte[]` parameter, which `adaptTo` had no case for.

## Decision

- `calleeFor` tries the registry's `/<key arity>` as well as `/<key arity - 1>` for an overloaded `impl` member, accepting the one whose parameter count matches the call.
- `adaptTo` copies an `Object[]` (a slice of a primitive) into the typed array a host signature declares (`emitUnboxHostArray`), and boxes a typed array into the slice (`emitBoxHostArray`), the conversions the host-call lowering already has for its own arguments and results. The copy is copy-in only: a host method that writes into its `byte[]` argument does not change the Lyric slice, as the AST lowering's marshalling has it.

## Verification

`scripts/ci/jvm-via-tir/externbytes.l` (2 of 2 functions from TIR, 0 of 2 before): an `impl` of `java.util.zip.Checksum` with two overloads, one taking a `slice[Byte]`, called from Lyric.
