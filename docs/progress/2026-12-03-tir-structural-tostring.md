# Structural toString on TIR (docs/70 phase 3c, D1034)

## What shipped

- The TIR is built from the file with its show sites passed through the `__lyric_str_*` helpers and the helpers added and checked, so `toString`, interpolation and `String +` of a record, union, enum, list or map lower from TIR on native and the JVM with the output of the AST path.
- Native: `structtostring.l` lowers every function from TIR. Remaining fallbacks seen on the JVM are other gaps (tuple parameters, `ULong.toULong`, `newListWithCapacity`), not this one.
