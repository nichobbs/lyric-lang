# Native: the array family, buffer writes, binding or-patterns and case destructuring lower from TIR (D1067)

Docs/70 phase 4a part 20. The strict census of the native sweep dropped by the functions that held the zero value of an array held as a list, the copy of an array of arrays, `==` on arrays of records and unions, `buffer.toSlice`, a write through a buffer of arrays, an or-pattern that binds, a destructuring `let` of a case pattern and a generic instance at an array type. A write to an array element of a buffer used to go to a stack temporary and be lost; it now addresses the element in place after making the buffer private (the AST path did this, so the TIR lowering had to). See `docs/decisions/D1067-*.md`.

Verified: `fixed_array`, `buffer` and `member_local_shadow` self-tests on `--target native`, and the native sweep.
