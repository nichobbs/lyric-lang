# MSIL via-TIR: slices of slices of any element (D1240)

docs/70 phase 4c, part 12, slice 2. `slice[slice[T]]` lowers from TIR for every inner element (D1209 covered scalar and `String`): an inner slice of records, unions or other class elements is held as the List-backed `object` it is. Fixture `slice_of_slices.l` gains `slice[slice[Marker]]`, `slice[slice[Double]]` and `slice[slice[Bool]]`.
