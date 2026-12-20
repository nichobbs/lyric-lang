# D1107: The `Option[Int]` `indexOf` and `lastIndexOf`, `Char.toInt`, `List.toArray` and `Exception.message` and `typeName` are lowered from TIR on dotnet (docs/70 phase 4c, part 6, slice 4)

**Status:** accepted; implemented.

## Decision

1. `s.indexOf(sub)` and `s.lastIndexOf(sub)` where the node is an `Option[Int]` (a file that imports `Std.String`) are the ordinal BCL search with the result built inline: `None` for `-1`, `Some(index)` otherwise, through the layouts of the standard library's `Option` cases. The `Int` spelling keeps the raw search; `lastIndexOf` is new for both.
2. `Char.toInt` is `conv.i4`.
3. `List[T].toArray()` of a scalar or `String` element is `List.ToArray`, the slice the AST lowering makes; a `List` of any other element falls back with the reason.
4. `e.message` and `e.typeName` of a caught exception (held as `object`) are `castclass System.Exception; callvirt get_Message` and `GetType().Name`, as the AST lowering emits them.

## Verification

`scripts/ci/msil-via-tir/builtins2.l` is lowered completely and prints what the AST build prints, run both ways in `msil-via-tir-e2e.sh`.
