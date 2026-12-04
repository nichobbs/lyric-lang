# D1085: the JVM TIR lowering checks array indexes and keeps array value semantics

Status: accepted (docs/70 phase 4b, part 7; #8613). Extends D1081, D1083 and D1084.

## Decision

Running the JVM self-test sweep with the TIR lowering on found four places where the lowering of `array[N, T]` (D1081, D1083) differed from the AST path, which the e2e fixtures did not reach. Each is fixed or sent back to the AST path:

- **Index checks.** The AST path gets the check from the contract elaborator's array pass (`a[i]` becomes a block that panics with `index i out of range for array[N]`); the TIR path does not go through that pass, so `lowerArrayIndex` emits the check itself, as native's `arrayIndexValue` does: a literal in range needs none, any other `Int` index is held in a local, compared against `0 ..< N` and panics with the same message. It applies to reads, writes and element places (D1084) of typed and `ArrayList`-form arrays. An array of an unknown length falls back.
- **Host `==`.** `==` and `!=` of host values call the package's `__lyricKeyEq` (D172), not `Objects.equals` (D1082 corrected).
- **Erased array elements.** An `Object` read back as an array is cast to the array's own descriptor (`[I`), not `Object[]`.
- **Generic records and `.copy`.** A field read of a generic record whose node type is a typed array but whose layout type differs (`data: array[2, T]` at `Tagged[Int]`) falls back, and so does a `.copy` that carries an array-typed (typed array or `ArrayList`) field over unchanged, because the copy owns its own array; the layout cannot tell such a field from a `List`, so a `List` field falls back too until the layout carries the Lyric type.

Fixtures: `arrayrefs.l` (a non-literal index inside an expression); the sweep's `fixed_array_panic_self_test.l`, `fixed_array_self_test.l`, `list_eq` (D172) and `inout_array_element_self_test.l` pass with the switch on and off.
