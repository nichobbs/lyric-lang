# 2026-12-16 - MSIL lowers host generic structs, generic static host methods, struct receivers and tuple collections from the typed IR (docs/70 phase 4c part 29, D1465, D1466)

A `ValueTuple` or `ValueTask` local, generic static host methods (`Array.IndexOf<T>`), struct default arguments (`JsonDocument.Parse`), `Char` constants, instance members of a closed generic struct, and sets and maps of tuples lower from the typed IR; the instance-call gap of docs/50 is closed for a closed-alias receiver. Fixture `lyric-compiler/lyric/host_generic_value_self_test.l`; `auto_ffi_self_test`, `structural_equality_collections_self_test` and `erased_receiver_narrowing_self_test` build strict in `scripts/ci/msil-via-tir-e2e.sh`.

Remaining: members of a generic struct called from source need the checker and builder (`T0121`); the strict census of the rest of the corpus and the `strictFor` flip (D1404), tracked on #8613.
