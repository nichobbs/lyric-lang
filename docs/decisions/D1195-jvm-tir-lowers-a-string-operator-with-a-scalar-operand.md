# D1195 - JVM TIR lowers a `String` operator with a scalar operand

**Status:** shipped

`s + n`, with `n` an `Int`, `Long`, `Bool`, `UInt`, `ULong`, `Byte`, `Double` or `Float` (or an inline range type over one), was a fallback of the JVM TIR lowering ("a String operator with an operand of type Int" in the corpus census, e.g. `Std.Format`'s `"" + n`). `Jvm.TirLower.lowerBinary` lowers it as the AST lowering does: the left operand, then the right operand through `lowerToStringValue` (the rendering interpolation and `print` use: an unsigned value through `toUnsignedString`, a `Byte` as its unsigned value, a `Double` or `Float` through `__lyricDStr`/`__lyricFStr` so a whole value has no trailing `.0`, any other scalar through `String.valueOf`), then `String.concat`. A `Char` operand keeps its own arm. Any other operand type (a record, a union, a host object) keeps the fallback with its reason, because the AST lowering's rendering of those (`Object.toString`) is not the language's `toString`.

Pinned by `scripts/ci/jvm-via-tir/strconcat.l` in `jvm-via-tir-e2e.sh` (8 of 8 functions lowered from TIR, output identical to the AST path and as specified).
