# Native: structured-key maps, map equality and key collections lower from TIR (D1044)

Docs/70 phase 4a (#8613). `Map[K, V]` with a record, union or array key, `==` and `!=` on maps, and the `dictGetKeys`/`dictGetValues` snapshot collections lower from TIR through the code generator's synthesised key hash and equality. Clears the `Dictionary` census entries of `llvm_collections_self_test.l`.
