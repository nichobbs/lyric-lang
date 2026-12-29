# `==` on a generic record with identity builds on .NET and native (#10425)

`==` and `!=` on an instance of a generic record with a `var` field (or a generic opaque type) failed with `I0004` on
`--target dotnet` and `N0007` on `--target native`; the JVM was already correct.

- MSIL: an instance of a generic record or opaque type is an `MGenericInst`, not an `MClass`, so the identity
  compare in `lowerBinary` did not claim it.
- Native: a generic record instance never set `TirRecLayout.identityEq`, and the typed-IR builder never set it for an
  opaque type, whose entry is built apart from the records'.

`record_semantics_self_test.l` covers records of value and reference type arguments, comparison inside generic code and
a generic opaque type, on all three targets.
