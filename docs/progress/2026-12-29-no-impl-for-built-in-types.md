# An `impl` for a built-in type is rejected (#10462, D1661)

`impl I for Int` (or `String`, a slice, an array, a tuple, a function type, a nullable) is T0268 at the `impl`
on every target; it used to type-check and then fail in every backend.
