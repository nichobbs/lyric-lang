# D933: strings and `println` are lowered from TIR on the JVM (docs/70 phase 4b, slice 2)

Status: accepted; shipped. Slice 2 of the plan of D930.

## Decision

`Jvm.TirLower` lowers `String` values: literals (`LPushString`), `+` and string interpolation as `String.concat`, `==` and `!=` as `String.equals`, the orderings as `String.compareTo` against zero (ordinal, as `equals` is), `length`, `match` on string literals (`equals` per arm), `toString` of `Int`, `Long`, `Bool` and `Char` as `String.valueOf` at the primitive's descriptor, and the builtins `println` and `print` of a `String` as `System.out.println`/`print`, the argument lowered before the receiver is pushed as the AST path does. A `String` parameter, local or result has the descriptor `Ljava/lang/String;`, which the descriptor check against the AST lowering confirms per function.

Not covered, and counted as fallbacks with their reasons: `toString` of `Float`, `Double`, `Byte`, `UInt` and `ULong` (the AST lowering normalises a whole `Double` to the .NET rendering `1500` and prints unsigned values with `toUnsignedString`, each a code-generator-owned sequence that is shared with the AST path before it can be reached from a TIR lowering), string indexing, and every `String` method beyond `length`.

## Verification

`scripts/ci/jvm-via-tir-e2e.sh` builds `scalars.l` (now with every function, `main` included, from TIR), `strings.l` and `text.l` both ways, requires identical output and the specified output, and requires every function lowered.
