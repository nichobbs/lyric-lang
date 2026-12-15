# D1421: the default methods of a generic interface are built as members, and a call through the interface counts the interface's parameters first (docs/70 phase 4b part 22)

**Status:** accepted; implemented. Closes #10064; lifts the restriction of D1419.

## Problem

D1419 built the default of a non-generic interface only. Building a generic interface's default (`Source[T].twice`) failed the verifier twice: a call through the interface (`src.twice()`) gave no type argument for the method's described parameter list (`call-type-args`), and a bare call of another member inside the default (`next()`) recorded no symbol entry for the interface method (`symbol-defined`), because the member name was taken from `recv.m(..)` calls only.

## Decision

1. `Tir.Build` names the member of a bare call by its single path segment (`callMemberName`), so a generic interface's method called inside a default is noted as a call through the interface.
2. A default with a body is described by its declaration, which counts the interface's parameters before its own (as a member of a generic type does). `Tir.Verify` accepts that convention for a call through the interface: when the call's own type arguments are fewer than the method's parameters by the interface's argument count, the interface's arguments come first in the substitution. A method described by its signature counts its own parameters only, as before.
3. The member sites of every interface default are built, generic or not, and the JVM interface emission asks the typed IR for each (`tirFirstInterfaceDefault`).

## Verification

`ifacedefault.l` (15 of 15 from TIR): a generic interface `Source[T]` whose default builds a `List[T]` from two calls of `next()`, called through `Source[Int]`.
