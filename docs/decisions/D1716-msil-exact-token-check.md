# D1716: the MSIL token check covers every predicted Method and Field token, by owner and name (#8894)

**Status:** accepted; implemented. Extends D1715.

## Context

D1715 checks function tokens only, and by name only. `Msil.Codegen.addPackageTokens` also predicts the rows of type
members, constructors, fields, singletons, static values, config fields and wire fields. A drift inside one type, or
between two types with members of the same name, passed that check, and the one-list refactor of #8894 needs a check
that catches any disagreement.

## Decision

After lowering, each predicted definition token (`0x06`, `0x04`) is checked against the lowered tables:

- A member of a type (method, constructor, `from`, `tryFrom`, field, singleton) must name that member and be owned by
  that TypeDef: the last TypeDef whose method or field list starts at or before the row. A generic type's TypeDef carries
  the arity suffix. A positional field alias (`field<n>`) is checked for the owner only.
- A function, wire member, static value, config field or wire field must name it (a dot-separated suffix of its
  qualified name, or that suffix with `_` for `.`).

A failure is the I0051 diagnostic and no assembly is written.

## Consequences

The pre-scan and emission can be rearranged with a build-time check on every row. The function check stays by name, as
functions live on host classes and owner instances.
