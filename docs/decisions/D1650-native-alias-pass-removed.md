# D1650: the native alias pass is removed (#8894 slice 3)

**Status:** accepted; shipped.

## Context

`Lyric.LlvmBridge` rewrote every type alias in a file to its target before the check and the code generator, so
neither ever saw one.  D1620-D1622 moved the native headers to the typed IR, leaving the pass with a few readers of
written type names.  dotnet and the JVM still expand a package's own aliases before the check.

## Decision

- The two native alias passes are deleted.  The checker sees aliases as written on `--target native`.
- `canonicalImplTargets` follows an `impl`'s target alias to whatever it stands for, and its interface alias to a
  named type, so a backend that keys members by the written names sees the type, and T0145 applies to
  `alias IntBox = Box[Int]`.  The pass is shared, so this rule holds on every target.  A path written with its package is looked up in that package, not by its bare name.
- `config` field types that are aliases are spelled out on native before the check.  The checker's G0009 rule and the
  reader the backend writes for each field go by the written name.
- T0212 judges a less visible alias in an exported signature by what it stands for.  An alias is transparent (§3 of the
  language reference), and no build reported it before, because each one expanded the package's own aliases first.
- Wire and aspect templates that a native interface carries have import aliases rewritten and keep type aliases, as on
  dotnet and the JVM.
