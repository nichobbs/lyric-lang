# MSIL via-TIR: arrays of arrays and record element zero values (D1242)

docs/70 phase 4c, part 12, item 4 slice 2. Copies of arrays of arrays (a loop that copies each element array), the zero value of arrays of arrays and of arrays of records, a record `.copy` that carries a nested array as a copy, and slices of arrays (`toSlice` of an array of arrays) lower from TIR. Fixture `nested_arrays.l`. Still on the AST path: `buffer[T]`, equality of arrays of arrays or records, generic instances with `out` parameters.
