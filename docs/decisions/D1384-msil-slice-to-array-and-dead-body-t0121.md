# D1384 - the MSIL typed-IR lowering takes a slice's `toArray`, and T0121 is a diagnostic while an AST body is dead (docs/70 phase 4c part 19)

**Status:** shipped (census findings #10015 and #10016 of the strict-for-every-package run)

Two findings of the strict census (`LYRIC_MSIL_TIR_STRICT=1` against `=0` over every library's tests) are closed before strict mode is widened:

- `slice.toArray` (#10016, `lyric-unicode`): a slice's `.toArray()` is the identity (docs/01 section 2.7), as the JVM lowering already reads it, so `Msil.TirLower` lowers the receiver and nothing else. Before, a strict package refused the function (I0004, "the builtin slice.toArray"). `scripts/ci/msil-via-tir/slice_to_array.l` runs it from the typed IR and from the AST lowering and requires the same output.
- T0121 (#10015, `lyric-ui`): the AST lowering's "member could not be resolved on its receiver, the receiver's type was erased" refusal is a panic. In a package that skips the AST monomorphiser the AST body of a function the typed IR took is dead, and its erased receivers are exactly what the skipped pass would have specialised. The refusal now goes through `deadBodyOrPanicMsil` as T0115, T0120 and T0123 do: a diagnostic dropped with the dead body when the typed IR took the owner, and a build error (a panic, outside a skipping package) otherwise.

Not changed: #10013 (a builder gap, owned by the coordinator) and #10014 (a call of an `impl` member of a restored record) stay open and are tolerated by strict mode until fixed.
