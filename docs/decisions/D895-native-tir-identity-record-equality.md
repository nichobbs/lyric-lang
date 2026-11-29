# D895: the native TIR lowering takes `==` and `!=` on a record with identity

Status: accepted (docs/70 phase 4a, part 11; D520 slice 58).

## Decision

`==` and `!=` on a heap record that has identity (a `var` field or a declared `ref record`, D157) lower from TIR as a pointer compare, written directly or reached through a type parameter (`same[T](a, b)` bound to the record: `Tir.Mono` leaves an `IoEq` at such a record, and rewrites only the structural records to `__lyric_eq_R`, D888).

`TirRecLayout` carries `identityEq`, set by the code generator for a non-generic heap record that is not in `heapValueRecords` (the set the AST path consults: a record that derives `Equals` or has no `var` field compares by fields). It is deliberately a positive marker: the lowering takes the pointer compare only when the layout says the record has identity, so a structural record the monomorphiser did not rewrite (an instance of a generic record, a record holding a list, #9500) still falls back with "an operator on #N" instead of silently comparing by pointer. That was the reason D892 dropped identity-lowering without the marker.

Covered by `scripts/ci/native-via-tir/identityeq.l`: direct and generic `==`/`!=` on equal-field records and on an alias, every function from TIR, the same output as the AST path, a clean AddressSanitizer run in `native-via-tir-e2e.sh`.
