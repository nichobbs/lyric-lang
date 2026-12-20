# 2026-12-16 - MSIL lowers value-generic protected types, buffers of arrays, array equality of records and options and overloads of generic record methods from the typed IR (docs/70 phase 4c part 28, D1462)

`Ring[N]` and `Slots[T, N]` instances, `buffer[array[N, T]]`, an array of buffers, `==` of arrays of records and of options holding arrays, the copy of a generic record that carries an array, and the overloads of a generic record's method lower from the typed IR. Fixture `scripts/ci/msil-via-tir/long_tail28.l`.

Under `LYRIC_MSIL_TIR_STRICT=1`, `value_generic_protected`, `buffer`, `fixed_array` and `method_default_args` self-tests no longer refuse a function. The members of a per-length protected class stay on the AST lowering (the typed IR's one generic member reads the length as a value parameter, which the MSIL lowering does not bind).

Remaining on #8613: host `HashSet`/`ValueTuple`/`ValueTask`/`VT[T]` values and `Map` of tuples (part 29), `List[Unit]` (#10092), part 27's open PRs, emptying `strictTolerated`.
