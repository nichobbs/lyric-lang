# D948: `String` methods and integer bit operations are lowered from TIR on the JVM (docs/70 phase 4b, slice 16)

Status: accepted; shipped. Slice 16 of the plan of D930.

## Decision

The built-ins the builder records by name (`String.trim`, `Int.shl`, ...) are lowered with the Java spellings of the AST lowering, found by sweeping the JVM self-tests for the most frequent fallback reasons:

- `String.contains` (a `CharSequence` parameter), `startsWith`, `endsWith`, `trim`/`trimStart`/`trimEnd` (`strip`, `stripLeading`, `stripTrailing`), `toUpper`/`toLower` (`toUpperCase`/`toLowerCase` with `Locale.ROOT`, as .NET's invariant conversions), `replace` (`CharSequence` parameters) and `substring` (one argument as Java's; two arguments `start, count` are `substring(start, start + count)`, a length where Java takes an end index);
- `Int`, `UInt`, `Long` and `ULong` `and`, `or`, `xor`, `shl` and `shr` (a logical shift for the unsigned types; a `Long`'s shift count is an `Int`), and `Int.toByte`/`UInt.toByte` (the low eight bits, a Lyric `Byte` is unsigned).

`indexOf`/`lastIndexOf` (which return `Option[Int]`), `normalize`/`isNormalized` and the `Byte` receivers stay on the AST path.

## Verification

`scripts/ci/jvm-via-tir/builtins.l` is built both ways by `jvm-via-tir-e2e.sh`; all seven functions are lowered from TIR. (Found on the way, in the AST lowering: `l.and(255)` with an `Int` literal for a `Long` parameter emits `land` over an `int`, a VerifyError; the fixture passes `Long` values. The TIR path widens the literal.)
