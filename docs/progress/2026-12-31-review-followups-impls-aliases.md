# Review follow-ups for impls and generic aliases (#10520, #10521, #10528, #10560)

- Tests: T0269 on nullable scrutinees; a bare generic alias (T0270), alias of a
  generic alias and a selectively imported generic alias; reject cases for a
  cyclic generic alias (T0017) and a value argument to a type parameter (T0109);
  a `Float`-backed distinct type in `foreign-impl-e2e.sh`.
- Cleanup: the MSIL record and union impl-method injection shares
  `addImplMethodsMsil`; `resolve_alias.l` builds the non-generic alias spelling
  in one place.
