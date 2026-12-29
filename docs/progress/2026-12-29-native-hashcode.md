# `hashCode` on native, and derived `Hash` that does not overflow (#10451)

- `hashCode(x)` had no lowering on `--target native`, so `@derive(Hash)` did not build there. It now uses the hash
  function the code generator already synthesises for map keys.
- A derived `hash` combined field hashes with checked `Int` arithmetic, so a record with a few `String` fields panicked
  with `arithmetic overflow` in a debug build. It wraps now.
- On the JVM, `hashCode` of `-0.0` differed from `hashCode` of `0.0`, so two equal union values could hash differently.

`structural_equality_self_test.l` covers all three on .NET, the JVM and native.
