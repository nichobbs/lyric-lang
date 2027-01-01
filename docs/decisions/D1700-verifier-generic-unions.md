# D1700: generic unions in proofs

**Status:** accepted. Part of #10592. Extends D1692 and D1712.

## Context

Generic unions were left unmodelled: their cases could not be constructed or matched in a proof.

## Decision

- A generic union with type parameters only is one parametric SMT datatype, a sort parameter per type
  parameter, as a generic record is (#8340). A payload may be one of those parameters or any payload D1712
  admits.
- A value's type arguments come from its declared type; a construction's from its payload. A construction
  that leaves one open (a case with no payload, or one not mentioning a parameter) fails closed (`V0033`).
- `==` on a generic union is not modelled, as for generic records.
- The verifier version is `lyric-verifier/3`, so proofs recorded earlier are made again (D1188).

## Not covered

Value generic parameters, payloads of another generic type (a union naming itself with its own parameters
among them), and `Float` and sequence payloads.
