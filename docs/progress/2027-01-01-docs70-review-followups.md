# docs/70: review follow-ups from D1678 and D1680

- `typeIsSettledInDecl` recurses into slices, arrays, nullables, tuples and function types, so a declared default
  under a composite naming `Self` is recorded at the declared type, as one under a named type already was.
- The old-interface key upgrade (D1678) keeps only the two synthesised keys that spell types
  (`__lyric_checked_T(T)`, `__lyric_eq_T(T,T)`). A user function whose name starts with `__lyric_` is keyed by
  parameter count like any other.
- Tests: the builder's default-argument paths (the gap error and a `Self`-typed default), `Self` on an interface
  signature through an interface round trip, and reject cases for same-arity method overloads and for a
  `slice[Int]` passed to `IEnumerable<Object>` or `IEnumerable<String>`.
