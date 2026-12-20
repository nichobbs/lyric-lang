# D1251: the interface records a generic type's invariants over the type's own parameters (docs/70 §9.2)

Status: accepted (docs/70 phase 6b part 2, slice 3). Extends D1250; requested by 3c part 12 (D1238), whose carried generics must keep the invariant-boundary checks of D507 for a generic record such as `Cell[T]`.

- A generic record's, exposed record's or opaque type's `__lyric_checked_T[G]` is built with the type's symbol as the function's own (`env.symOverride`), so each type parameter of the clause expressions is `TParam(type, i)`, the same convention as the type's field types in the interface. A consumer substitutes the arguments of its instance for the type's parameters (`substOwnerArgs`) when it synthesises its own `__lyric_checked_T`.
- The entry is `complete` under the same conditions as a non-generic type's (every clause recorded, the checker's body of the expected shape). A generic protected type's clauses are still not recorded (`complete = false`): its receiver is declared by the member machinery, not by a checker function; nothing needs it yet.
- Supersedes the D1250 statement that a generic type's clauses are not recorded.

Covered by `iface_build_self_test.l`.
