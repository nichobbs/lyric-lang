# D1727: union payloads may instantiate generic types, and a union may name itself

**Status:** accepted. Part of #10592. Extends D1700 and D1712.

## Context

D1700 left payloads of another generic type unmodelled, a union naming itself with its own parameters among them.

## Decision

- A payload may be `Option`, `Result`, or an instantiation of a generic union or value record, when its type arguments
  are payloads the verifier admits. A generic value record is admitted on the same terms as a non-generic one.
- A union may name itself only at its own type parameters in order, with a case that does not. The solver rejects a
  type nested through another datatype (`Node(Option[Tree])`) or at other arguments (`Down(Deep[Option[T]])`), so
  neither is declared.
- The verifier version is `lyric-verifier/4`, so proofs recorded earlier are made again (D1188).

## Also fixed

An imported contract's `match` arm bindings were read as union cases, which dropped the whole callee silently; they are
now bindings in their arm. Imported generic unions are modelled, not only a file's own.

## Not covered

`Float` payloads (`Float` fails closed in proofs generally), sequence payloads (a slice makes the union mutable in the
heap model), records that can be changed in place, and value generic parameters.
