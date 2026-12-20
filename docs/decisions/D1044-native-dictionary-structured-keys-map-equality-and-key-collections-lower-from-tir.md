# D1044: native `Dictionary` with record, union and array keys, `==` on maps and key and value collections lower from TIR

Status: accepted (docs/70 phase 4a, #8613; follows D1043).

## Decision

The strict census showed three `Dictionary` shapes in `llvm_collections_self_test.l` that stayed on the AST path:

- A map keyed by a record, union or array (#8167): `mapType` refuses any key that is not a `String` or scalar. A structured key is accepted (a tuple, list, map, closure or task is not), and `newMapOf` builds such a map with `lyric_map_new_custom` over the hash and equality functions the code generator synthesises per key type. They reach the lowering through the existing scan protocol (`mapKeyHash` and `mapKeyEq` over the key type, `ensureMapKeyHash`/`ensureMapKeyEq`), and key slots are the boxes `slotOf` already makes.
- `==` and `!=` on two maps (#8600): `lyric_map_equal` over the value-slot equality (`mapKeyEq` over the value type), as the AST path emits.
- `dictGetKeys` and `dictGetValues` return `Dictionary+KeyCollection` and `Dictionary+ValueCollection`, which are the runtime's snapshot lists: `listElemTy` reads them as lists of the key and value type, so the local and a `for` over it lower.

## Consequences

The three census entries of `llvm_collections_self_test.l` lower from TIR, under the existing ASan cases.
