# D918 - `List[T].toList()` is a shallow copy the checker types and every backend lowers

**Status:** accepted, implemented in `Lyric.TypeChecker`, `Msil.Codegen`, `Jvm.Codegen` and the native TIR lowering (docs/70 phase 3c; #9541, found by phase 4a part 14)

## Decision

1. **The checker types it.** `xs.toList()` on a stdlib `List[T]` is a zero-parameter call returning a `List[T]` (the member list of docs/01 already named it, D-progress-1054). Before, only a `slice[T]` receiver had it, so a `List` receiver was an untyped member: I0002 "the checker gave no usable type" at the builder gate, and with an annotation, "no case for an extern call with no host metadata". The call is recorded as the built-in `List.toList`, which the builder builds like `List.toArray`.
2. **Every backend copies.** MSIL copies the elements of a concrete `List<e>` into a fresh `List<e>` with the loop `.toList()` already used for a slice (reading the typed element of a `List<e>` instead of unboxing an `object`); the JVM builds `new ArrayList(source)`; native adds `List.toList` beside `List.toArray` and `slice.toList` in its copy lowering. A source and its copy are independent: an element added to either does not reach the other.
3. **Out of scope, filed:** `List.set` has no MSIL lowering (T0120 at codegen), though docs/01 lists it; tracked as its own issue.

## Tests

`list_tolist_self_test.l` (dotnet and the JVM: copy contents, independence, empty list, reference elements); `scripts/ci/native-via-tir/listtolist.l`, run both paths and under AddressSanitizer by `native-via-tir-e2e.sh`.
