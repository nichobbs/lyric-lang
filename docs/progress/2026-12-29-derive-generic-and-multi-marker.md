# Derives on generic types, and every marker of `@derive(A, B)` (#10447)

- `@derive(Equals)` (and `Hash`, `Show`, `Ord`) on a generic record or union was an internal compiler error: the derived
  helpers named the bare type. They now take the type's own parameters; `Ord` requires them to be `Compare`.
- Only the first marker of `@derive(A, B)` was derived, so `value.show()` under `@derive(Equals, Show)` failed with
  `T0245`. Every marker is derived now.

`structural_equality_self_test.l` covers generic records and unions on all three targets, and
`structural_equality_collections_self_test.l` covers `Hash` on .NET and the JVM (`hashCode` does not lower on native,
#10451).
