# D937: record patterns, destructuring `val` and `?` are lowered from TIR on the JVM (docs/70 phase 4b, slice 6)

Status: accepted; shipped. Slice 6 of the plan of D930.

## Decision

1. **The middle-end passes that do not depend on the target run on the unit's TIR**, in the order native runs them (D534): `Lyric.Tir.Propagate` turns `?` into a `match` that returns the failure rebuilt at the declared result type, `Lyric.Tir.Unsigned` turns the checked and corrected `ULong` conversions into blocks over a `CvReinterpret`, `Lyric.Tir.Loops` turns loop `invariant:` clauses into asserts, then the JVM's own `Lyric.Tir.Erase` (D931), last, so it marks the constructions the first pass made. `CvReinterpret` is the identity on the JVM (`Int`/`UInt` are one `int`, `Long`/`ULong` one `long`). A function whose body still holds an `XPropagate` after the pass, or an assert, keeps falling back.

2. **A record pattern** `P { x = 0, y }` over a record is a class check-free field test: the class is the type's, each named field is read and matched like a case pattern's payload (an erased payload is unerased from the declaration, D935); over a case written with field names the case class is tested first. A destructuring `val` is a `match` arm with one irrefutable pattern whose mismatch label leads to a trap.

## Verification

`scripts/ci/jvm-via-tir/patterns.l` (record patterns with literals, strings and bindings, a destructuring `val`, `?` over `Result` and over `Option`) is built both ways by `jvm-via-tir-e2e.sh`, with the same output and every function lowered from TIR.
