# D1732: sequence payloads and value-generic unions in proofs

**Status:** accepted. Part of #10592. Extends D1712 and D1727.

## Context

D1727 left sequence payloads unmodelled, on the ground that a slice makes the union mutable in the heap model, and
value generic parameters. A slice is never written (D400), and an array or buffer held by a union is a value of its
own (docs/01 §2.7), so neither is mutable state the proof would have to track.

## Decision

- A payload may be a slice, array or buffer of admitted payloads, including an array or slice field of a value record
  used as a payload. The union then has no modelled `==` when it holds a slice or a buffer.
- A value generic parameter only sizes arrays, so it is not a datatype parameter: one datatype serves every length,
  as it already does for value-generic records, and an array it sizes has an unknown length. Value-generic records are
  payloads on the same terms.
- A pattern binding of a payload carries the facts of its declared type: integer width, range bounds and sequence
  length. The element type of a sequence over a type parameter is unknown, so an element write to one fails closed.
- The verifier version is `lyric-verifier/5`, so proofs recorded earlier are made again (D1188).

## Not covered

A record with a `var` field, or holding one, is not a payload. Its fields are shared by reference and the proof has no
heap model, so a write through another alias would change a value the datatype treats as fixed. It stays fail closed.
`Float` payloads fail closed as `Float` does everywhere in proofs (#8141).
