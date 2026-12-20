# 2026-12-08: carried generics over generic invariant types (D1239)

A carried public generic whose parameter or result is a generic type with `invariant:` clauses is no longer held back (docs/70 phase 3c part 13). The consumer writes a generic construction checker over the type's own parameters, `Tir.Mono` specialises it per instance, and the boundary checks of D507 run on the TIR path with the AST path's panic text. See D1239.
