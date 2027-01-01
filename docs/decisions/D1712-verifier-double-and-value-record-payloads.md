# D1712: `Double` and value-record union payloads in proofs

**Status:** accepted. Part of #10592. Extends D1692.

## Context

D1692 modelled a union as a datatype only when its payloads were integers, `Bool`, `String` or other such
types, so a union with a `Double` or record payload could not be matched on in a proof. Separately, a record
declared before the record one of its fields names made the solver query malformed ("unknown sort").

## Decision

- `Double` and value records are payloads. A value record is non-generic, has no `var` field, and each field
  is an integer, `Bool`, `String`, `Double`, a modelled union or enum, or another value record. A record that
  can be changed in place is excluded, because the union would keep the old contents in the proof.
- `==` on a union holding a `Double` stays unmodelled: the solver's datatype equality is not the runtime's
  comparison of floats. Matching and payload reads are modelled.
- A goal's datatypes are declared after the ones their fields name, whatever the source order.
- The verifier version is `lyric-verifier/2`, so proofs recorded before this change are made again (D1188).

## Not covered

Generic unions, sequence and type-parameter payloads, and `Float` payloads (`Float` fails closed in proofs).
