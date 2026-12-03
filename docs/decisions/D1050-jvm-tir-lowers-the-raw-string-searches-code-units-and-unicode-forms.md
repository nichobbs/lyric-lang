# D1050: the JVM TIR lowering covers `indexOf`, `lastIndexOf`, `codeUnitAt`, `normalize` and `isNormalized` of `String`

Status: accepted (docs/70 phase 4b, part 6; #8613).

## Decision

`Jvm.TirLower` lowers the five `String` builtins that stayed on the AST path (about 1500 functions in a build of the standard library):

- `s.codeUnitAt(i)` is `String.charAt(I)C`: the raw UTF-16 unit as an `Int`, with none of the surrogate check of `s[i]`.
- `s.normalize()` and `s.isNormalized()` are `java.text.Normalizer.normalize` and `isNormalized` with `Normalizer.Form.NFC`, the default of the .NET methods they mirror. (Native refuses both on purpose, D909.)
- `s.indexOf(needle)` and `s.lastIndexOf(needle)` are `String.indexOf(String)I` and `lastIndexOf(String)I`, `-1` when absent, **only when the node's type is `Int`**. With `import Std.String` the checker types the method spelling as `Option[Int]` (#6496) and the call is a call of `Std.String`'s function, not this builtin, so the lowering decides from the type on the node and never from an import.

`lowerBuiltin` takes the node's type for that. The fixture `scripts/ci/jvm-via-tir/strsearch.l` runs through both paths in `jvm-via-tir-e2e.sh`.
